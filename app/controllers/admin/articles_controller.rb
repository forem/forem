module Admin
  class ArticlesController < Admin::ApplicationController
    layout "admin"

    after_action only: %i[update unpin] do
      Audit::Logger.log(:moderator, current_user, params.dup)
    end

    ADMIN_ARTICLE_COLUMNS = %i[
      id user_id favorited_by_user_id title path published published_from_feed
      published_at created_at updated_at crossposted_at featured approved
      email_digest_eligible video main_image main_image_background_hex_color
      score max_score baseline_score public_reactions_count comments_count
      page_views_count article_notices_count cached_tag_list co_author_ids
      hidden_billboard_locations marked_as_spam_at
    ].freeze
    USER_NOTES_CACHE_EXPIRY = 4.hours
    USER_NOTES_PREVIEW_LIMIT = 3
    SHOW_REACTIONS_LIMIT = 100

    ARTICLES_ALLOWED_PARAMS = [
      :featured,
      :social_image,
      :body_markdown,
      :approved,
      :email_digest_eligible,
      :main_image_background_hex_color,
      :user_id,
      :max_score,
      :baseline_score,
      :co_author_ids_list,
      :published_at,
      { context_notes_attributes: %i[id body_markdown], hidden_billboard_locations: [] },
    ].freeze

    def index
      case params[:state]
      when /top-/
        months_ago = params[:state].split("-")[1].to_i.months.ago
        @articles = articles_top(months_ago)
      when "chronological"
        @articles = articles_chronological
      else
        @articles = articles_mixed
        @featured_articles = articles_featured
      end

      pinned_id = PinnedArticle.id
      @pinned_article = if pinned_id
                          Article.published.from_subforem.select(*ADMIN_ARTICLE_COLUMNS).find_by(id: pinned_id)
                        end
      @articles = @articles.where.not(id: @pinned_article.id) if @pinned_article
      @articles = @articles.without_count.load
      @featured_articles = @featured_articles.load if @featured_articles

      loaded_articles = @articles.to_a
      loaded_articles.concat(@featured_articles.to_a) if @featured_articles
      loaded_articles << @pinned_article if @pinned_article
      preload_article_item_associations(loaded_articles)
      preload_user_notes_summaries(loaded_articles)
      preload_privileged_reaction_counts(loaded_articles.map(&:id).uniq)
    end

    def show
      @article = Article.select(*ADMIN_ARTICLE_COLUMNS).find(params[:id])
      load_show_details
      load_site_notices
    end

    def update
      article = Article.find(params[:id])

      if article.update(article_params.merge(admin_update: true))
        flash[:success] = I18n.t("admin.articles_controller.saved")
      else
        flash[:danger] = article.errors_as_sentence
      end

      redirect_to admin_article_path(article.id)
    end

    def create_site_notice
      saved = with_locked_article_for_site_notice do
        @new_site_notice = @article.article_notices.build(owner: nil)
        authorize @new_site_notice, :create?
        @new_site_notice.assign_attributes(site_notice_params)
        next false unless @new_site_notice.save

        log_site_notice("create_site_notice", @new_site_notice.id)
        true
      end

      if saved
        redirect_to admin_article_path(@article.id, anchor: "site-notice-admin"),
                    status: :see_other, flash: { success: I18n.t("views.admin.site_notice_admin.saved") }
      else
        load_show_details
        @can_manage_site_notices = true
        @site_notices = @article.article_notices.site_owned.display_order.to_a
        render :show, status: :unprocessable_entity
      end
    end

    def update_site_notice
      saved = with_locked_article_for_site_notice do
        authorize @article, :manage_site_notice?
        @site_notice = @article.article_notices.find(params[:notice_id])
        authorize @site_notice, :update?
        next false unless @site_notice.update(site_notice_params)

        log_site_notice("update_site_notice", @site_notice.id) if @site_notice.saved_changes?
        true
      end

      if saved
        redirect_to admin_article_path(@article.id, anchor: "site-notice-admin"),
                    status: :see_other, flash: { success: I18n.t("views.admin.site_notice_admin.saved") }
      else
        load_show_details
        @can_manage_site_notices = true
        @site_notices = @article.article_notices.site_owned.display_order.map do |notice|
          notice.id == @site_notice.id ? @site_notice : notice
        end
        @new_site_notice = ArticleNotice.new(placement: "body")
        render :show, status: :unprocessable_entity
      end
    end

    def remove_site_notice
      with_locked_article_for_site_notice do
        notice = @article.article_notices.find_by(id: params[:notice_id])
        if notice
          authorize notice, :destroy?
          notice.destroy!
          log_site_notice("remove_site_notice", notice.id)
        else
          authorize @article.article_notices.build, :destroy?
        end
      end

      redirect_to admin_article_path(@article.id, anchor: "site-notice-admin"),
                  status: :see_other, flash: { success: I18n.t("views.admin.site_notice_admin.removed") }
    end

    def unpin
      article = Article.find(params[:id])

      PinnedArticle.remove

      respond_to do |format|
        format.html do
          flash[:danger] = I18n.t("admin.articles_controller.unpinned")
          redirect_to admin_article_path(article.id)
        end
        format.js do
          preload_user_notes_summaries([article])
          render partial: "admin/articles/article_item", locals: { article: article }, content_type: "text/html"
        end
      end
    end

    def pin
      article = Article.find(params[:id])

      PinnedArticle.set(article)

      respond_to do |format|
        format.html do
          flash[:success] = I18n.t("admin.articles_controller.pinned")
          redirect_to admin_article_path(article.id)
        end
        format.js do
          preload_user_notes_summaries([article])
          render partial: "admin/articles/article_item", locals: { article: article }, content_type: "text/html"
        end
      end
    end

    def unfavorite
      article = Article.find(params[:id])

      Favorites::Remove.call(favoritable: article, admin: current_user)

      flash[:success] = I18n.t("admin.articles_controller.favorite_removed")
      redirect_to admin_article_path(article.id)
    end

    private

    def with_locked_article_for_site_notice
      Article.transaction do
        @article = Article.lock.find(params[:id])
        yield
      end
    end

    def site_notice_params
      params.expect(article_notice: %i[body_markdown placement])
    end

    def log_site_notice(action, notice_id)
      Audit::Logger.log(
        :moderator,
        current_user,
        { "action" => action, "article_id" => @article.id, "article_notice_id" => notice_id },
      )
    end

    def load_site_notices
      @can_manage_site_notices = policy(@article).manage_site_notice?
      return unless current_user&.any_admin? && !current_user.spam_or_suspended?

      @site_notices = if @article.article_notices_count.positive?
                        @article.article_notices.site_owned.display_order.to_a
                      else
                        []
                      end
      @new_site_notice = ArticleNotice.new(placement: "body") if @can_manage_site_notices
    end

    def load_show_details
      preload_article_item_associations([@article])
      preload_user_notes_summaries([@article])
      preload_privileged_reaction_counts([@article.id])

      @current_tab = params[:tab] == "quality_reactions" ? "quality_reactions" : "flags"
      load_show_tab_reactions
    end

    def articles_top(months_ago)
      Article.published.from_subforem
        .where("published_at > ?", months_ago)
        .select(*ADMIN_ARTICLE_COLUMNS)
        .order(public_reactions_count: :desc)
        .page(params[:page])
        .per(50)
    end

    def articles_chronological
      Article.published.from_subforem
        .select(*ADMIN_ARTICLE_COLUMNS)
        .order(published_at: :desc)
        .page(params[:page])
        .per(50)
    end

    def articles_mixed
      Article.published.from_subforem
        .select(*ADMIN_ARTICLE_COLUMNS)
        .order(hotness_score: :desc)
        .page(params[:page])
        .per(30)
    end

    def articles_featured
      Article.published.or(Article.where(published_from_feed: true))
        .featured.from_subforem
        .where("published_at > ?", Time.current)
        .select(*ADMIN_ARTICLE_COLUMNS)
        .order(published_at: :desc)
    end

    def article_params
      params.require(:article).permit(ARTICLES_ALLOWED_PARAMS)
    end

    def authorize_admin
      authorize Article, :access?, policy_class: InternalPolicy
    end

    def preload_scoped(records, associations, scope = nil)
      return if records.empty?

      ActiveRecord::Associations::Preloader.new(records: records, associations: associations, scope: scope).call
    end

    def preload_article_item_associations(articles)
      return if articles.empty?

      preload_scoped(articles, :favorited_by_user, User.select(:id, :username))
      preload_scoped(articles, :user, User.select(:id, :username, :updated_at))
      preload_scoped(articles.filter_map(&:user).uniq(&:id), :roles)
      preload_scoped(articles, :context_notes, ContextNote.select(:id, :article_id, :tag_id, :body_markdown))
      preload_scoped(articles.flat_map(&:context_notes), :tag, Tag.select(:id, :name))
    end

    def preload_user_notes_summaries(articles)
      @user_notes_summaries = {}
      users = articles.filter_map(&:user).uniq(&:id)
      return if users.empty?

      keys_by_user = users.index_with { |u| "admin-user-notes-summary-#{u.id}-#{u.updated_at&.to_fs(:nsec)}" }
      cached = Rails.cache.read_multi(*keys_by_user.values)
      missed_users = keys_by_user.each_with_object([]) do |(user, key), missed|
        cached.key?(key) ? @user_notes_summaries[user.id] = cached[key] : missed << user
      end
      return if missed_users.empty?

      populate_user_notes_summaries(missed_users, keys_by_user)
    end

    def populate_user_notes_summaries(missed_users, keys_by_user)
      ranked_notes = Note.where(noteable_type: "User", noteable_id: missed_users.map(&:id))
        .select(
          :id, :noteable_id, :author_id, :content, :created_at,
          "COUNT(*) OVER (PARTITION BY noteable_id) AS notes_count",
          "ROW_NUMBER() OVER (PARTITION BY noteable_id ORDER BY id DESC) AS rn"
        )
      notes_by_user_id = Note.from(ranked_notes, :notes)
        .where("rn <= ?", USER_NOTES_PREVIEW_LIMIT)
        .select(:id, :noteable_id, :author_id, :content, :created_at, :notes_count)
        .order(:id).group_by(&:noteable_id)

      author_ids = notes_by_user_id.values.flatten.filter_map(&:author_id).uniq
      usernames = author_ids.empty? ? {} : User.where(id: author_ids).pluck(:id, :username).to_h

      missed_users.each do |user|
        notes = notes_by_user_id[user.id] || []
        recent = notes.map do |note|
          { content: note.content, author_username: usernames[note.author_id], created_at: note.created_at }
        end
        summary = { count: notes.first&.read_attribute(:notes_count).to_i, recent: recent }
        @user_notes_summaries[user.id] = summary
        Rails.cache.write(keys_by_user[user], summary, expires_in: USER_NOTES_CACHE_EXPIRY)
      end
    end

    def load_show_tab_reactions
      counts = @privileged_reaction_counts[@article.id] || {}
      if @current_tab == "quality_reactions"
        categories = ReactionCategory.privileged.map(&:to_s) - ["vomit"]
        has_any = categories.any? { |category| counts[category].to_i.positive? }
        @quality_reactions = load_bounded_privileged_reactions(categories, has_any: has_any)
      else
        @vomit_reactions = load_bounded_privileged_reactions(["vomit"], has_any: counts["vomit"].to_i.positive?)
      end
    end

    def load_bounded_privileged_reactions(categories, has_any:)
      return [] unless has_any

      reactions = @article.reactions
        .select(:id, :user_id, :category, :status, :points, :created_at, :updated_at)
        .where(category: categories).order(id: :desc)
        .page(params[:page]).per(SHOW_REACTIONS_LIMIT).without_count.load
      preload_scoped(reactions.to_a, :user, User.select(:id, :name))
      reactions
    end

    def preload_privileged_reaction_counts(article_ids)
      @countable_vomits = Hash.new(0)
      @privileged_reaction_counts = Hash.new { |h, k| h[k] = {} }
      return if article_ids.empty?

      Reaction.privileged_category
        .where(reactable_type: "Article", reactable_id: article_ids)
        .group(:reactable_id, :category, :status)
        .count
        .each do |(article_id, category, status), count|
          @privileged_reaction_counts[article_id][category] =
            @privileged_reaction_counts[article_id].fetch(category, 0) + count
          @countable_vomits[article_id] += count if category == "vomit" && status != "invalid"
        end
    end
  end
end
