class CommentsController < ApplicationController
  UNRENDERED_ARTICLE_COLUMNS = %w[body_markdown body_html semantic_embedding reading_list_document].freeze
  # The settings page (and CommentPolicy#settings?) only reads these, so skip the comment's body,
  # processed HTML and ~3KB TOASTed semantic_embedding vector.
  SETTINGS_COMMENT_COLUMNS = %i[id user_id commentable_id commentable_type].freeze
  # The permalink header only links to the parent comment and shows its title (Comment#path and
  # Comment#title), so skip its body_markdown and ~3KB TOASTed semantic_embedding vector.
  PARENT_HEADER_COMMENT_COLUMNS = %i[id user_id ancestry deleted hidden_by_commentable_user processed_html].freeze
  HAS_DISCUSSION_LOCK = Arel.sql(
    "EXISTS (SELECT 1 FROM discussion_locks WHERE discussion_locks.article_id = comments.commentable_id " \
    "AND comments.commentable_type = 'Article')",
    retryable: true,
  ).as("has_discussion_lock")

  before_action :set_comment, only: %i[update destroy]
  before_action :set_cache_control_headers, only: [:index]
  before_action :authenticate_user!, only: %i[preview create hide unhide]
  after_action :verify_authorized
  after_action only: %i[moderator_create admin_delete] do
    Audit::Logger.log(:moderator, current_user, params.dup)
  end

  # GET /comments
  # GET /comments.json
  # rubocop:disable Metrics/CyclomaticComplexity
  # rubocop:disable Metrics/PerceivedComplexity
  def index
    skip_authorization
    @comment = Comment.new

    # The permalink page never reads the root comment's ~3KB TOASTed semantic_embedding vector
    if params[:id_code].present?
      @root_comment = Comment.select(*(Comment.column_names - Comments::Tree::UNRENDERED_COLUMNS), HAS_DISCUSSION_LOCK)
        .find(params[:id_code].to_i(26))
    end
    preload_root_article if @root_comment
    redirect_if_different_subforem if @root_comment

    if @root_comment
      # 404 for all low-quality for not signed in
      not_found if @root_comment.score < Comment::LOW_QUALITY_THRESHOLD && !user_signed_in?
      set_admin_access
      # 404 only for < -400 w/o children for all except admins
      not_found if !@is_admin && @root_comment.score < Comment::HIDE_THRESHOLD && !@root_comment.has_children?
    end

    set_user
    if @podcast
      @commentable = @user.podcast_episodes.find_by(slug: params[:slug]) if @user.podcast_episodes
    else
      set_commentable
      @discussion_lock = discussion_lock_for_index if @commentable.is_a?(Article)
      not_found unless comment_should_be_visible?
    end

    @commentable_type = @commentable.class.name if @commentable
    @root_parent_comment = load_root_parent_comment if @root_comment
    @discussion_notices = resolve_discussion_notices

    set_surrogate_key_header @commentable.record_key if @commentable
  end
  # rubocop:enable Metrics/CyclomaticComplexity
  # rubocop:enable Metrics/PerceivedComplexity

  # GET /comments/1
  # GET /comments/1.json
  # GET /comments/1/edit

  def edit
    @comment = Comment.find(params[:id_code].to_i(26))
    authorize @comment
    @parent_comment = @comment.parent
    @commentable = @comment.commentable
  end

  # POST /comments
  # POST /comments.json
  def create
    rate_limit!(rate_limit_to_use)
    @comment = CommentCreator.build_comment(permitted_attributes(Comment), current_user: current_user)

    # authorize & permit depend on @comment
    authorize @comment
    permit_commenter

    if @comment.save
      if @comment.invalid?
        render json: { error: I18n.t("comments_controller.create.failure") }, status: :unprocessable_entity
        return
      end
      record_feed_event
      render partial: "comments/comment", formats: :json
    elsif (comment = Comment.where(
      body_markdown: @comment.body_markdown,
      commentable_id: @comment.commentable_id,
      ancestry: @comment.ancestry,
    )[1])

      comment.destroy
      render json: { error: I18n.t("comments_controller.create.failure") }, status: :unprocessable_entity
    else
      message = @comment.errors_as_sentence
      render json: { error: message }, status: :unprocessable_entity
    end

  # See https://github.com/forem/forem/pull/5485#discussion_r366056925
  # for details as to why this is necessary
  rescue ModerationUnauthorizedError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue Pundit::NotAuthorizedError => e
    message = I18n.t("comments_controller.create.authorization_error", error: e)
    render json: { error: message }, status: :unauthorized
  rescue RateLimitChecker::LimitReached
    raise
  rescue StandardError => e
    skip_authorization

    message = I18n.t("comments_controller.markdown", error: e)
    render json: { error: message }, status: :unprocessable_entity
  end

  def moderator_create
    return if rate_limiter.limit_by_action(:comment_creation)

    response_template = ResponseTemplate.find(params[:response_template][:id])
    authorize response_template, :use_template_for_moderator_comment?

    moderator = User.find(Settings::General.mascot_user_id)
    @comment = Comment.new(permitted_attributes(Comment))
    @comment.user_id = moderator.id
    @comment.body_markdown = response_template.content
    authorize @comment

    if @comment.save
      Notification.send_new_comment_notifications_without_delay(@comment)
      Mention.create_all(@comment)

      render json: { status: I18n.t("comments_controller.create.success"), path: @comment.path }
    elsif (@comment = Comment.where(body_markdown: @comment.body_markdown,
                                    commentable_id: @comment.commentable.id,
                                    ancestry: @comment.ancestry)[0])
      render json: { status: I18n.t("comments_controller.create.failure") }, status: :conflict
    else
      render json: { status: @comment&.errors&.full_messages&.to_sentence }, status: :unprocessable_entity
    end
  rescue Pundit::NotAuthorizedError => e
    message = I18n.t("comments_controller.create.authorization_error", error: e)
    render json: { error: message }, status: :unauthorized
  rescue StandardError => e
    skip_authorization

    message = I18n.t("comments_controller.markdown", error: e)
    render json: { error: "error", status: message }, status: :unprocessable_entity
  end

  # PATCH/PUT /comments/1
  # PATCH/PUT /comments/1.json
  def update
    authorize @comment

    if @comment.update(permitted_attributes(@comment).merge(edited_at: Time.zone.now))
      Mention.create_all(@comment)

      # The following sets variables used in the index view. We render the
      # index view directly to avoid having to redirect.
      #
      # Redirects lead to a race condition where we redirect to a cached view
      # after updating data and we don't bust the cache fast enough before
      # hitting the view, therefore stale content ends up being served from
      # cache.
      #
      # https://github.com/forem/forem/issues/10338#issuecomment-693401481
      @root_comment = @comment
      @commentable = @comment.commentable
      @commentable_type = @comment.commentable_type

      case @commentable_type
      when "PodcastEpisode"
        @user = @commentable&.podcast
      when "Article"
        # user could be a user or an organization
        @user = @commentable&.user
        @article = @commentable
      else
        @user = @commentable&.user
      end
      @root_parent_comment = load_root_parent_comment

      render :index
    else
      @commentable = @comment.commentable
      flash.now[:error] = I18n.t("comments_controller.markdown", error: @commentable.errors_as_sentence)
      render :edit
    end
  rescue StandardError => e
    @commentable = @comment.commentable
    flash.now[:error] = I18n.t("comments_controller.markdown", error: e)
    render :edit
  end

  # DELETE /comments/1
  # DELETE /comments/1.json
  def destroy
    authorize @comment
    if @comment.is_childless?
      @comment.destroy
    else
      @comment.deleted = true
      @comment.save!
    end
    Comments::Count.call(@comment.commentable, recalculate: true) if @comment.commentable.is_a?(Article)
    redirect = @comment.commentable&.path || user_path(current_user)
    # NOTE: Brakeman doesn't like redirecting to a path, because of a "possible
    # unprotected redirect". Using URI.parse().path is the recommended workaround.
    redirect_to Addressable::URI.parse(redirect).path, notice: I18n.t("comments_controller.delete.notice")
  end

  def delete_confirm
    @comment = Comment.find(params[:id_code].to_i(26))
    authorize @comment
  end

  def preview
    skip_authorization
    begin
      permitted_body_markdown = permitted_attributes(Comment)[:body_markdown]
      renderer = ContentRenderer.new(permitted_body_markdown, source: self, user: current_user)
      processed_html = renderer.process.processed_html
    rescue StandardError => e
      processed_html = I18n.t("comments_controller.markdown_html", error: e)
    end
    respond_to do |format|
      format.json { render json: { processed_html: processed_html }, status: :ok }
    end
  end

  def settings
    @comment = Comment.select(*SETTINGS_COMMENT_COLUMNS).find(params[:id_code].to_i(26))
    authorize @comment
    @notification_subscription = NotificationSubscription.find_or_initialize_by(
      user_id: @comment.user_id,
      notifiable_id: @comment.id,
      notifiable_type: "Comment",
      config: "all_comments",
    )
    render :settings
  end

  def hide
    @comment = Comment.find(params[:comment_id])
    authorize @comment
    success = @comment.update(hidden_by_commentable_user: true)

    if success
      @comment&.commentable&.update_column(:any_comments_hidden, true)
      if params[:hide_children] == "1"
        @comment.descendants.includes(:user, :commentable).find_each do |c|
          c.update(hidden_by_commentable_user: true)
        end
      end
      render json: { hidden: "true" }, status: :ok
    else
      render json: { errors: @comment.errors_as_sentence, status: 422 }, status: :unprocessable_entity
    end
  end

  def unhide
    @comment = Comment.find(params[:comment_id])
    authorize @comment
    @comment.hidden_by_commentable_user = false
    if @comment.save
      @commentable = @comment&.commentable
      @commentable&.update_columns(
        any_comments_hidden: @commentable.comments.exists?(hidden_by_commentable_user: true),
      )
      render json: { hidden: "false" }, status: :ok
    else
      render json: { errors: @comment.errors_as_sentence, status: 422 }, status: :unprocessable_entity
    end
  end

  def admin_delete
    @comment = Comment.find(params[:comment_id])
    authorize @comment
    @comment.deleted = true

    if @comment.save
      Comments::Count.call(@comment.commentable, recalculate: true) if @comment.commentable.is_a?(Article)
      redirect_url = @comment.commentable&.path
      if redirect_url
        flash[:success] = I18n.t("comments_controller.delete.notice")
        redirect_to Addressable::URI.parse(redirect_url).path
      else
        redirect_to_comment_path
      end
    else
      redirect_to_comment_path
    end
  end

  private

  # for spam content we need to remove cache control headers to access current_user to check admin access
  # so that admins could have access to spam articles, profiles and comments (by direct url)
  def set_admin_access
    return unless user_signed_in?

    unset_cache_control_headers
    @is_admin = current_user&.any_admin?
  end

  def comment_should_be_visible?
    if @article
      @article.published?
    else
      @root_comment
    end
  end

  def record_feed_event
    article = @comment.commentable if @comment.commentable.is_a?(Article)
    return unless article

    FeedEvent.record_journey_for(current_user,
                                 article: article,
                                 category: :comment)
  end

  def set_user
    if (@user = User.find_by(username: params[:username]) || Organization.find_by(slug: params[:username]))
      @root_comment.association(:user).target = @user if @user.is_a?(User) && @root_comment&.user_id == @user.id
    elsif (@podcast = Podcast.find_by(slug: params[:username]))
      @user = @podcast
    else
      not_found
    end
  end

  def load_root_parent_comment
    return unless @root_comment.depth.positive?

    parent = Comment.select(*PARENT_HEADER_COMMENT_COLUMNS).find_by(id: @root_comment.parent_id)
    return unless parent

    loaded_user = [@user, (@root_comment.user if @root_comment.association(:user).loaded?),
                   (@article.user if @article&.association(:user)&.loaded?)].detect do |candidate|
      candidate.is_a?(User) && candidate.id == parent.user_id
    end
    if loaded_user
      parent.association(:user).target = loaded_user
    else
      ActiveRecord::Associations::Preloader.new(
        records: [parent], associations: :user, scope: User.select(:id, :username),
      ).call
    end
    parent
  end

  # The comments page never reads the article's TOASTed semantic_embedding vector or
  # reading_list_document search tsvector, so load the root comment's article without detoasting them.
  def preload_root_article
    return unless @root_comment.commentable_type == "Article" && @root_comment.commentable_id

    @root_comment.association(:commentable).target =
      Article.select(Article.column_names - UNRENDERED_ARTICLE_COLUMNS).find_by(id: @root_comment.commentable_id)
  end

  def set_commentable
    @commentable = @root_comment&.commentable ||
      @user.articles.select(Article.column_names - UNRENDERED_ARTICLE_COLUMNS).find_by(slug: params[:slug]) || nil
    return unless @commentable.is_a?(Article)

    @article = @commentable
    @article.association(:user).target = @user if @user.is_a?(User) && @article.user_id == @user.id
    return unless @user.is_a?(Organization) && @article.organization_id == @user.id

    @article.association(:organization).target = @user
  end

  def discussion_lock_for_index
    # Permalinks only need the reply-button flag. The full discussion also displays the lock reason.
    return @root_comment[:has_discussion_lock] if @root_comment&.commentable == @commentable

    @commentable.discussion_lock
  end

  def resolve_discussion_notices
    return [] unless @root_comment.nil? &&
      @article&.published? &&
      !@article.scheduled? &&
      @article.article_notices_count.positive?

    @article.article_notices.for_placement("discussion").display_order.includes(:owner).to_a
  end

  # Use callbacks to share common setup or constraints between actions.
  def set_comment
    @comment = Comment.find(params[:id])
  end

  def redirect_to_comment_path
    flash[:error] = I18n.t("comments_controller.delete.error")
    redirect_to "#{@comment.path}/mod"
  end

  def rate_limit_to_use
    if current_user.decorate.considered_new?
      :comment_antispam_creation
    else
      :comment_creation
    end
  end

  def permit_commenter
    return unless user_blocked?

    raise ModerationUnauthorizedError, I18n.t("comments_controller.moderated")
  end

  def user_blocked?
    return false if current_user.blocked_by_count.zero?

    blocked_by_commentable_author = UserBlock.blocking?(@comment.commentable.user_id, current_user.id)
    blocked_by_comment_author = @comment.parent && UserBlock.blocking?(@comment.parent.user_id, current_user.id)

    blocked_by_commentable_author || blocked_by_comment_author || blocker_upthread?(@comment.parent)
  end

  def blocker_upthread?(comment)
    return false unless comment&.parent

    thread_authors_ids = comment.ancestors.pluck(:user_id)
    UserBlock.exists?(blocker_id: thread_authors_ids, blocked_id: current_user.id)
  end

  def redirect_if_different_subforem
    commentable = @root_comment.commentable
    return unless commentable.present? && commentable.class.name == "Article"

    if should_redirect_to_subforem?(commentable)
      redirect_to URL.comment(@root_comment), allow_other_host: true, status: :moved_permanently
    end
  end
end
