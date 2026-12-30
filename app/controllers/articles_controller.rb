class ArticlesController < ApplicationController
  include ApplicationHelper

  STATS_REACTIONS_LIMIT = 500
  private_constant :STATS_REACTIONS_LIMIT

  before_action :require_editor_document, only: %i[new edit]
  before_action :disable_stats_caching, only: %i[stats]

  # NOTE: It seems quite odd to not authenticate the user for the :new action.
  before_action :authenticate_user!, except: %i[feed new short_link]
  before_action :set_article, only: %i[edit manage update destroy stats admin_unpublish admin_featured_toggle
                                       admin_mark_as_spam admin_unmark_as_spam]
  # NOTE: Consider pushing this check into the associated Policy.  We could choose to raise a
  #       different error which we could then rescue as part of our exception handling.
  before_action :check_suspended, only: %i[new create update edit manage destroy delete_confirm]
  before_action :set_cache_control_headers, only: %i[feed]
  after_action :verify_authorized

  ##
  # [@jeremyf] - My dreamiest of dreams is to move this to the ApplicationController.  But it's very
  #              presence could create some havoc with our edge caching.  So I'm scoping it to the
  #              place where the code is likely to raise an ApplicationPolicy::UserRequiredError.
  #
  #              I still want to enable this, but first want to get things mostly conformant with
  #              existing expectations.  Note, in config/application.rb, we're rescuing the below
  #              exception as though it was a Pundit::NotAuthorizedError.
  #
  #              The difference being that rescue_from is an ALWAYS use case.  Whereas the
  #              config/application.rb uses the config.consider_all_requests_local to determine if
  #              we bubble the exception up or handle it.
  #
  # rescue_from ApplicationPolicy::UserRequiredError, with: :respond_with_request_for_authentication

  def feed
    # [@jeremyf] - I am a firm believer that we should check authorization.  However, in this case,
    #              based on our implementation constraints and assumptions, the `#feed` action will
    #              almost certainly be available to everyone (what's in the feed will vary
    #              signficantly).  So while I would love an `authorize(Article)` here, I will make
    #              do with a comment.
    skip_authorization

    @articles = Article.feed.select(:cached_user_name).order(published_at: :desc).page(page_number_param).per(12)
    @latest = request.path == latest_feed_path

    @organization = custom_domain_org
    if @organization
      @user = @organization
      @articles = @articles.where(organization_id: @organization.id)
      if params[:tag]
        handle_tag_feed
      end
    else
      @articles = if params[:username]
                    handle_user_or_organization_feed
                  elsif params[:tag]
                    handle_tag_feed
                  elsif @latest
                    @articles
                      .where("score > ?", Articles::Feeds::Latest::MINIMUM_SCORE)
                  else
                    @articles
                      .with_at_least_home_feed_minimum_score
                  end
    end

    # Load once up front; `any?` on an unloaded relation would issue an extra EXISTS query.
    not_found unless @articles&.load&.any?

    user_keys = if @user&.respond_to?(:profile_identity_cache_keys)
                  @user.profile_identity_cache_keys
                else
                  Array.wrap(@user&.record_key)
                end
    set_surrogate_key_header("articles-feed", *user_keys, @tag&.record_key, *@articles.map(&:record_key))
    set_cache_control_headers(10.minutes.to_i, stale_while_revalidate: 30, stale_if_error: 1.day.to_i)

    render_rss_feed
  end

  def short_link
    skip_authorization
    code = params[:code].to_s.downcase
    id = code.reverse.to_i(26)
    @article = Article.published.find_by(id: id)

    if @article
      set_surrogate_key_header("articles/#{@article.id}")
      set_cache_control_headers(1.hour.to_i)
      redirect_to @article.path
    else
      not_found
    end
  end

  # @note The /new path is a unique creature.  We want to ensure that folks coming to the /new with
  #       a prefill of information are first prompted to sign-in, and then given a form that
  #       prepopulates with that pre-fill information.  This is a feature that StackOverflow and
  #       CodePen use to have folks post on Dev.
  def new
    base_editor_assignments

    @article, needs_authorization = Articles::Builder.call(@user, @tag, @prefill)

    if needs_authorization
      authorize(Article)
    else
      skip_authorization

      # We want the query params for the request (as that is where we have the prefill).  The
      # `request.path` excludes the query parameters, so we're going with the `request.url` which
      # includes the parameters.
      store_location_for(:user, request.url)
    end
  end

  def edit
    authorize @article

    @version = @article.has_frontmatter? ? "v1" : "v2"
    @user = @article.user
    @organizations = @user&.member_organizations
    @user_approved_liquid_tags = Users::ApprovedLiquidTags.call(@user)
  end

  def manage
    authorize @article

    if policy(@article).manage_organization_notice?
      @organization_notice = organization_notice_for(@article) || ArticleNotice.new(placement: "body")
    end
    load_manage_details
  end

  def save_organization_notice
    saved = with_organization_notice_article do
      @organization_notice = organization_notice_for(@article) ||
        @article.article_notices.build(owner: @article.organization)
      authorize @organization_notice, :manage_as_organization?
      next false unless @organization_notice.update(params.expect(article_notice: %i[body_markdown placement]))

      if @organization_notice.saved_changes?
        log_organization_notice(@organization_notice.previously_new_record? ? :create : :update, @organization_notice)
      end
      true
    end

    if saved
      redirect_to_organization_notice(:saved)
    else
      load_manage_details
      render :manage, status: :unprocessable_entity
    end
  end

  def remove_organization_notice
    with_organization_notice_article do
      notice = organization_notice_for(@article)
      if notice
        authorize notice, :destroy_as_organization?
        notice.destroy!
        log_organization_notice(:remove, notice)
      end
    end
    redirect_to_organization_notice(:removed)
  end

  def preview
    authorize Article

    begin
      renderer = ContentRenderer.new(params[:article_body], source: Article.new, user: current_user)
      result = renderer.process_article
      processed_html = result.processed_html
      front_matter = result.front_matter.to_h
    rescue StandardError => e
      @article = Article.new(body_markdown: params[:article_body])
      @article.errors.add(:base, ErrorMessages::Clean.call(e.message))
    end

    respond_to do |format|
      if @article
        format.json { render json: @article.errors, status: :unprocessable_entity }
      else
        format.json do
          if front_matter["tags"]
            tags = Article.new.tag_list.add(front_matter["tags"], parser: ActsAsTaggableOn::TagParser)
          end
          # A YAML list or number in front matter isn't an image URL; skip it instead of raising.
          if front_matter["cover_image"].is_a?(String)
            cover_image = ApplicationController.helpers.cloud_cover_url(front_matter["cover_image"])
          end

          raw_disclosure = front_matter["ai_disclosure_level"] || front_matter["ai_disclosure"]
          ai_disclosure_level = Article.normalize_ai_disclosure_level(raw_disclosure)&.to_s || raw_disclosure

          render json: {
            processed_html: processed_html,
            title: front_matter["title"],
            tags: tags,
            cover_image: cover_image,
            ai_disclosure_level: ai_disclosure_level
          }, status: :ok
        end
      end
    end
  end

  def create
    authorize Article
    @user = current_user
    article_params_json[:subforem_id] ||= RequestStore.store[:subforem_id]
    article = Articles::Creator.call(@user, article_params_json.merge(created_via: :web),
                                     co_author_invitee_ids: co_author_invitee_ids)

    if article.persisted?
      if article.type_of == "status"
        redirect_to article.path
      else
        render json: { id: article.id, current_state_path: article.decorate.current_state_path }, status: :ok
      end
    else
      render json: article.errors.to_json, status: :unprocessable_entity
    end
  end

  def update
    authorize @article
    @user = @article.user || current_user

    updated = Articles::Updater.call(@user, @article, article_params_json, co_author_invitee_ids: co_author_invitee_ids)

    respond_to do |format|
      format.html do
        # TODO: JSON should probably not be returned in the format.html section
        if article_params_json[:archived] && @article.archived # just to get archived working
          render json: @article.to_json(only: [:id], methods: [:current_state_path])
          return
        end
        if params[:destination]
          redirect_to(Addressable::URI.parse(params[:destination]).path)
          return
        end
        if params[:article][:video_thumbnail_url]
          redirect_to("#{@article.path}/edit")
          return
        end
        render json: { status: 200 }
      end

      format.json do
        if updated.success
          render json: @article.to_json(only: [:id], methods: [:current_state_path]), status: :ok
        else
          render json: @article.errors.to_json, status: :unprocessable_entity
        end
      end
    end
  end

  def delete_confirm
    @article = Article.find_by(slug: params[:slug])
    not_found unless @article
    authorize @article
  end

  def destroy
    authorize @article
    Articles::Destroyer.call(@article)
    respond_to do |format|
      format.html { redirect_to "/dashboard", notice: I18n.t("articles_controller.deleted") }
      format.json { head :no_content }
    end
  end

  def stats
    authorize @article
    if @article.organization_id && current_user.org_member?(@article.organization_id)
      @organization_id = @article.organization_id
    end
    return unless @article.ever_published?

    load_stats_reactions
  end

  def admin_unpublish
    authorize @article

    result = Articles::Unpublish.call(current_user, @article)

    if result.success
      Audit::Logger.log(:moderator, current_user, params.dup)
      Note.create(
        noteable: @article.user,
        reason: "unpublish_article",
        content: "#{current_user.username} unpublished post with ID #{@article.id}",
        author: current_user,
      )

      render json: { message: "success", path: @article.current_state_path }, status: :ok
    else
      render json: { message: @article.errors.full_messages }, status: :unprocessable_entity
    end
  end

  def admin_mark_as_spam
    authorize @article

    result = Articles::MarkAsSpam.call(current_user, @article)

    if result.success
      record_spam_moderation(reason: "mark_article_as_spam",
                             content: "#{current_user.username} marked post with ID #{@article.id} as spam")

      render json: { message: "success", path: @article.current_state_path }, status: :ok
    else
      render json: { message: @article.errors.full_messages }, status: :unprocessable_entity
    end
  end

  def admin_unmark_as_spam
    authorize @article

    if @article.update(marked_as_spam_at: nil)
      record_spam_moderation(reason: "unmark_article_as_spam",
                             content: "#{current_user.username} removed the spam mark from post with ID #{@article.id}")

      render json: { message: "success", path: @article.current_state_path }, status: :ok
    else
      render json: { message: @article.errors.full_messages }, status: :unprocessable_entity
    end
  end

  def admin_featured_toggle
    authorize @article

    @article.featured = params.dig(:article, :featured).to_i == 1

    if @article.save
      render json: { message: "success", path: @article.current_state_path }, status: :ok
    else
      render json: { message: @article.errors.full_messages }, status: :unprocessable_entity
    end
  end

  def discussion_lock_confirm
    # This allows admins to also use this action vs searching only in the current_user.articles scope
    @article = Article.find_by(slug: params[:slug])
    not_found unless @article
    authorize @article

    @discussion_lock = DiscussionLock.new
  end

  def discussion_unlock_confirm
    # This allows admins to also use this action vs searching only in the current_user.articles scope
    @article = Article.find_by(slug: params[:slug])
    not_found unless @article
    authorize @article

    @discussion_lock = @article.discussion_lock
  end

  private

  def with_organization_notice_article
    organization = Organization.find_by!(slug: params[:username])
    Article.transaction do
      @article = organization.articles.lock.find_by!(slug: params[:slug])
      authorize @article, :manage_organization_notice?
      yield
    end
  end

  def organization_notice_for(article)
    article.article_notices.organization_owned.where(owner_id: article.organization_id).order(:id).first
  end

  def log_organization_notice(operation, notice)
    Audit::Logger.log(
      :moderator,
      current_user,
      { "action" => "#{operation}_organization_notice", "article_id" => @article.id,
        "article_notice_id" => notice.id, "organization_id" => @article.organization_id },
    )
  end

  def redirect_to_organization_notice(status)
    redirect_to article_manage_path(username: @article.organization.slug, slug: @article.slug,
                                    anchor: "section-organization-notice"),
                status: :see_other, flash: { success: I18n.t("views.manager.organization_notice.#{status}") }
  end

  def load_manage_details
    @article = @article.decorate
    @discussion_lock = @article.discussion_lock
    @user = @article.user
    @organizations = @user&.member_organizations
    # TODO: fix this for multi orgs
    @org_members = @organization.users.pluck(:name, :id) if @organization
  end

  # Already-open pages may still run an older InstantClick bundle. It stores
  # successful HTML responses in memory independently of HTTP cache headers.
  # A 204 makes it navigate to the original URL on click, never on hover.
  def require_editor_document
    response.headers["Cache-Control"] = "private, no-store"
    return unless internal_navigation?

    # A bookmarked internal URL needs a real page too. Preserve query order
    # and escaping because the complete URL identifies a local draft.
    if editor_document_navigation?
      query = request.query_string.split("&").reject { |part| CGI.unescape(part.partition("=").first) == "i" }
      redirect_to [request.path, query.join("&").presence].compact.join("?")
    else
      head :no_content
    end
  end

  def editor_document_navigation?
    mode = request.headers["Sec-Fetch-Mode"]
    return mode == "navigate" if mode.present?
    return false if request.xhr? || request.headers["Sec-Fetch-Dest"] == "empty"

    # Browsers without fetch metadata request HTML for a document. Forem's
    # InstantClick uses the default XMLHttpRequest Accept header (*/*).
    request.headers["Accept"].to_s.include?("text/html")
  end

  def base_editor_assignments
    @user = current_user
    @version = @user.setting.editor_version if @user
    @organizations = @user&.member_organizations
    # Signed-out GET /new(:template) renders only the sign-in prompt, and Articles::Builder
    # only reads name and submission_template when building a tag-prefilled draft for a user.
    if @user && params[:template].present?
      @tag = Tag.select(:id, :name, :submission_template).find_by(name: params[:template])
    end
    @prefill = params[:prefill].to_s.gsub("\\n ", "\n").gsub("\\n", "\n")
    @user_approved_liquid_tags = Users::ApprovedLiquidTags.call(@user)
  end

  def handle_user_or_organization_feed
    if (@user = User.select(:id, :name, :username, :profile_image).find_by(username: params[:username]))
      @articles = @articles.where(user_id: @user.id)
    elsif (@user = Organization.select(:id, :name, :slug, :profile_image).find_by(slug: params[:username]))
      @articles = @articles.where(organization_id: @user.id)
    end
  end

  def handle_tag_feed
    tag = Tag.select(:id, :name, :alias_for).find_by(name: params[:tag].to_s.downcase)
    return unless tag

    tag_name = tag.alias_for.presence || tag.name
    @tag = tag.alias_for.present? ? Tag.select(:id, :name).find_by(name: tag_name) : tag
    @articles = @articles.cached_tagged_with(tag_name)
  end

  def render_rss_feed
    allowed_tags = MarkdownProcessor::AllowedTags::FEED
    allowed_attributes = MarkdownProcessor::AllowedAttributes::FEED
    scrubber = FeedMarkdownScrubber.new
    descriptions = nil

    if request.format.rss? && ForemNative.available?
      descriptions = native_feed_item_descriptions(
        allowed_tags: allowed_tags,
        allowed_attributes: allowed_attributes,
        scrubber: scrubber,
      )
      if (xml = serialize_rss_feed_natively(descriptions))
        render plain: xml, content_type: "application/xml"
        return
      end
    end

    # When the native XML serializer declines, hand the already-sanitized descriptions to the
    # Builder template so it doesn't sanitize every body again behind a Redis fetch_multi.
    render layout: false, content_type: "application/xml", locals: {
      articles: @articles,
      user: @user,
      tag: @tag,
      latest: @latest,
      allowed_tags: allowed_tags,
      allowed_attributes: allowed_attributes,
      scrubber: scrubber,
      precomputed_descriptions: descriptions
    }
  end

  def serialize_rss_feed_natively(descriptions)
    items_flat = native_rss_items_flat(descriptions)
    return unless items_flat

    ForemNative.serialize_rss_feed_xml(native_rss_channel_fields, items_flat)
  end

  def native_feed_item_descriptions(allowed_tags:, allowed_attributes:, scrubber:)
    descriptions = {}
    fallback_articles = nil

    @articles.each do |article|
      html = article.processed_html.to_s
      if html.empty?
        descriptions[article.id] = ""
      elsif (sanitized = ForemNative.sanitize_feed_html(html))
        descriptions[article.id] = sanitized
      else
        (fallback_articles ||= []) << article
      end
    end

    if fallback_articles
      descriptions.merge!(
        helpers.feed_item_descriptions(
          fallback_articles,
          tags: allowed_tags,
          attributes: allowed_attributes,
          scrubber: scrubber,
        ),
      )
    end

    descriptions
  end

  def native_rss_channel_fields
    community = community_name
    custom_domain = request.env["forem.custom_domain_org"].present?
    self_href = utf8_request_url(request.original_url)

    if @user
      title = "#{community}: #{@user.name}"
      user_handle = @user.instance_of?(User) ? "@#{@user.username}" : @user.slug
      description = "The latest articles on #{community} by #{@user.name} (#{user_handle})."
      channel_link = custom_domain ? utf8_request_url(request.base_url) : app_url(@user.path)
      image_url = app_url(@user.profile_image_90)
      [title, description, channel_link, true, image_url, title, channel_link, self_href, "en"]
    elsif @tag
      [
        "#{community}: #{@tag.name}",
        "The latest articles tagged '#{@tag.name}' on #{community}.",
        tag_url(@tag),
        false, nil, nil, nil,
        self_href,
        "en"
      ]
    elsif @latest
      [
        "#{community}: Latest",
        "The most recent articles on #{community}.",
        "#{app_url}/latest",
        false, nil, nil, nil,
        self_href,
        "en"
      ]
    else
      [
        community,
        "The most recent home feed on #{community}.",
        app_url,
        false, nil, nil, nil,
        self_href,
        "en"
      ]
    end
  end

  def native_rss_items_flat(descriptions)
    custom_domain = request.env["forem.custom_domain_org"].present?
    base_url = utf8_request_url(request.base_url) if custom_domain
    is_user = @user.instance_of?(User)
    user_name = @user.name if is_user

    items_flat = Array.new(@articles.size * 8)
    idx = 0
    @articles.each do |article|
      published_at = article.published_at
      if published_at && !(published_at.respond_to?(:tv_sec) && published_at.respond_to?(:utc_offset))
        return nil
      end

      article_link = custom_domain ? "#{base_url}/#{article.slug}" : app_url(article.path)

      items_flat[idx] = article.title
      items_flat[idx + 1] = is_user ? user_name : (article.cached_user_name.presence || article.user.name)
      items_flat[idx + 2] = published_at&.tv_sec
      items_flat[idx + 3] = published_at&.utc_offset
      items_flat[idx + 4] = article_link
      items_flat[idx + 5] = article_link
      items_flat[idx + 6] = descriptions[article.id]
      items_flat[idx + 7] = article.cached_tag_list
      idx += 8
    end
    items_flat
  end

  # Puma provides Rack URL strings as ASCII-8BIT; ForemNative requires UTF-8-compatible
  # encodings and otherwise returns nil, causing production feeds to fall back to Builder.
  def utf8_request_url(url)
    return url unless url.is_a?(String) && url.encoding == Encoding::ASCII_8BIT

    utf8 = url.dup.force_encoding(Encoding::UTF_8)
    utf8.valid_encoding? ? utf8 : url
  end

  def record_spam_moderation(reason:, content:)
    Audit::Logger.log(:moderator, current_user,
                      { "controller" => controller_name, "action" => action_name, "article_id" => @article.id })
    Note.create(noteable: @article.user, reason: reason, content: content, author: current_user)
  end

  def set_article
    owner = User.find_by(username: params[:username]) || Organization.find_by(slug: params[:username])
    found_article = if params[:slug] && owner
                      owner.articles.find_by(slug: params[:slug])
                    else
                      Article.includes(:user).find(params[:id])
                    end
    @article = found_article || not_found
  end

  # TODO: refactor all of this update logic into the Articles::Updater possibly,
  # ideally there should only be one place to handle the update logic
  def article_params_json
    return @article_params_json if @article_params_json

    params.require(:article) # to trigger the correct exception in case `:article` is missing

    params["article"].transform_keys!(&:underscore)

    allowed_params = if params["article"]["version"] == "v1"
                       %i[body_markdown]
                     else
                       %i[
                         title body_markdown main_image published description video_thumbnail_url
                         tag_list canonical_url series collection_id archived published_at timezone
                         published_at_date published_at_time type_of body_url subforem_id ai_disclosure_level
                       ]
                     end

    # Allow video_source_url only for supported hosts; a blank value removes the cover video
    if params["article"].key?("video_source_url") &&
        Article.permitted_video_source_url?(params["article"]["video_source_url"])
      allowed_params << :video_source_url
    end

    # NOTE: the organization logic is still a little counter intuitive but this should
    # fix the bug <https://github.com/forem/forem/issues/2871>
    if org_admin_user_change_privilege
      allowed_params << :user_id
    end

    if params["article"].key?("organization_id") && allowed_to_change_org_id?
      # change the organization of the article only if explicitly asked to do so
      allowed_params << :organization_id
    end

    allowed_params << :co_author_ids_list if allowed_to_manage_org_co_authors?

    manage_published_at_params

    @article_params_json = params.require(:article).permit(allowed_params)
  end

  # The editor's co-author invitee list, or nil to leave the article's invitations untouched (the
  # list wasn't sent, or invitations aren't enabled). Invitees must follow the author, so only the
  # author manages them; an admin editing someone else's post leaves them alone.
  def co_author_invitee_ids
    article_params_json # normalizes the editor's camelCased keys
    return unless params["article"].key?("co_author_invitee_ids")
    return if @article && @article.user_id != current_user.id
    return unless feature_flag_enabled?(:co_author_invitations)

    params.require(:article).permit(co_author_invitee_ids: [])[:co_author_invitee_ids] || []
  end

  def manage_published_at_params
    time_zone_str = params["article"].delete("timezone")

    time = params["article"].delete("published_at_time")
    date = params["article"].delete("published_at_date")

    if date.present?
      time_zone = Time.find_zone(time_zone_str)
      time_zone ||= Time.find_zone("UTC")
      params["article"]["published_at"] = time_zone.parse("#{date} #{time}")
    elsif params["article"]["version"] != "v1" && !params["article"]["from_dashboard"]
      params["article"]["published_at"] = nil
    end
  end

  def allowed_to_change_org_id?
    return true if current_user.any_admin?

    potential_user_id = effective_author_id
    potential_org_id = requested_organization_id || @article&.organization_id
    return false unless OrganizationMembership.member.exists?(user_id: potential_user_id,
                                                              organization_id: potential_org_id)

    # Require admin membership in the target organization when editing or attributing to another author
    potential_user_id == current_user.id || current_user.org_admin?(potential_org_id)
  end

  def org_admin_user_change_privilege
    return false unless @article && params.dig(:article, :user_id).present?
    return false if params["article"].key?("organization_id") && requested_organization_id.blank?

    # if current_user is an org admin of the article's org
    current_user.org_admin?(@article.organization_id) &&
      # and if the author being changed to belongs to the article's org
      OrganizationMembership.member.exists?(user_id: params[:article][:user_id],
                                            organization_id: @article.organization_id)
  end

  def effective_author_id
    return params[:article][:user_id].to_i if org_admin_user_change_privilege

    @article&.user_id || current_user.id
  end

  def allowed_to_manage_org_co_authors?
    organization_id = effective_organization_id

    organization_id.present? && current_user.org_admin?(organization_id)
  end

  def effective_organization_id
    return requested_organization_id if params["article"].key?("organization_id") && allowed_to_change_org_id?

    @article&.organization_id
  end

  def requested_organization_id
    params["article"]["organization_id"].presence
  end

  def disable_stats_caching
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["Surrogate-Control"] = "no-store"
  end

  def load_stats_reactions
    # Gems are stored on the article itself rather than as Reactions, so they
    # are surfaced separately in the Reaction History.
    @gem_given_by = @article.favorited_by_user
    @gem_given_at = @article.favorited_at

    public_categories = Reaction.public_reaction_types.filter_map { |slug| ReactionCategory[slug] }
    @reaction_labels = stats_reaction_labels(public_categories)
    @reaction_category = stats_reaction_category
    @reactions = load_filtered_stats_reactions
    counts = stats_reaction_counts
    @reaction_breakdown = build_reaction_breakdown(public_categories, counts)
    @total_reactions_history_count = counts.values.sum + (@gem_given_by ? 1 : 0)
  end

  def stats_reaction_labels(public_categories)
    # i18n-tasks-use t('views.stats.reaction_categories.like')
    # i18n-tasks-use t('views.stats.reaction_categories.unicorn')
    # i18n-tasks-use t('views.stats.reaction_categories.exploding_head')
    # i18n-tasks-use t('views.stats.reaction_categories.raised_hands')
    # i18n-tasks-use t('views.stats.reaction_categories.fire')
    labels = public_categories.each_with_object({}) do |category, map|
      slug = category.slug.to_s
      map[slug] = I18n.t(slug, scope: "views.stats.reaction_categories", default: category.name)
    end
    labels["gem"] = I18n.t("views.stats.gem")
    labels
  end

  def stats_reaction_category
    return unless params[:category].is_a?(String)

    params[:category].presence_in(Reaction.public_reaction_types + ["gem"])
  end

  def load_filtered_stats_reactions
    return [] if @reaction_category == "gem"

    scope = @article.reactions.public_category
    scope = scope.where(category: @reaction_category) if @reaction_category
    scope.order(created_at: :desc).limit(STATS_REACTIONS_LIMIT).includes(:user).to_a
  end

  def stats_reaction_counts
    if @reaction_category.nil? && @reactions.size < STATS_REACTIONS_LIMIT
      return @reactions.each_with_object(Hash.new(0)) { |reaction, tally| tally[reaction.category] += 1 }
    end

    @article.reactions.public_category.group(:category).count
  end

  def build_reaction_breakdown(public_categories, counts)
    items = public_categories.filter_map do |category|
      slug = category.slug.to_s
      count = counts.fetch(slug, 0)
      next unless count.positive? || @reaction_category == slug

      { category: slug, label: @reaction_labels.fetch(slug), icon: category.icon, count: count }
    end

    if @gem_given_by || @reaction_category == "gem"
      items << { category: "gem", label: @reaction_labels.fetch("gem"), icon: "gem", count: @gem_given_by ? 1 : 0 }
    end
    items
  end
end
