class StoriesController < ApplicationController
  helper ProfileHelper

  DEFAULT_HOME_FEED_ATTRIBUTES_FOR_SERIALIZATION = {
    only: %i[
      title path id user_id comments_count public_reactions_count organization_id
      reading_time video_thumbnail_url video video_duration_in_minutes
      experience_level_rating experience_level_rating_distribution cached_user cached_organization
      listing_category_id
    ],
    methods: %i[
      readable_publish_date cached_tag_list_array flare_tag class_name
      cloudinary_video_url video_duration_in_minutes published_at_int published_timestamp
    ]
  }.freeze

  SIGNED_OUT_RECORD_COUNT = 60
  REDIRECT_VIEW_PARAMS = %w[moderate admin].freeze
  UNRENDERED_ARTICLE_COLUMNS = %w[body_markdown semantic_embedding reading_list_document].freeze
  # ArticleDecorator#long_markdown? only checks whether body_markdown is non-blank and > 900 chars;
  # compute that boolean in SQL so article show never transfers the full Markdown payload.
  # Match Rails' Unicode whitespace explicitly, independent of PostgreSQL collation.
  # Keep database work bounded: OCTET_LENGTH reads the TOAST header without detoasting, and the
  # length/non-blank checks inspect only a (threshold + 1)-character prefix slice. The full value
  # is scanned only when that whole prefix is whitespace.
  LONG_MARKDOWN_NON_BLANK = "'[^\t\n\v\f\r \u0085\u00A0\u1680\u2000\u2001\u2002\u2003\u2004\u2005" \
                            "\u2006\u2007\u2008\u2009\u200A\u2028\u2029\u202F\u205F\u3000]'".freeze
  LONG_MARKDOWN_PREFIX =
    "SUBSTRING(articles.body_markdown FROM 1 FOR #{ArticleDecorator::LONG_MARKDOWN_THRESHOLD + 1})".freeze
  LONG_MARKDOWN_PROJECTION = Arel.sql(
    "CASE WHEN COALESCE(OCTET_LENGTH(articles.body_markdown), 0) <= #{ArticleDecorator::LONG_MARKDOWN_THRESHOLD} " \
    "THEN FALSE WHEN CHAR_LENGTH(#{LONG_MARKDOWN_PREFIX}) <= #{ArticleDecorator::LONG_MARKDOWN_THRESHOLD} THEN FALSE " \
    "WHEN #{LONG_MARKDOWN_PREFIX} ~ #{LONG_MARKDOWN_NON_BLANK} THEN TRUE " \
    "ELSE articles.body_markdown ~ #{LONG_MARKDOWN_NON_BLANK} END",
    retryable: true,
  ).as("long_markdown")
  # Over 99.9% of articles have neither a discussion lock nor a context note; project
  # index-only EXISTS checks onto the article lookup to skip two DB round-trips per page view.
  HAS_DISCUSSION_LOCK_PROJECTION = Arel.sql(
    "EXISTS (SELECT 1 FROM discussion_locks WHERE discussion_locks.article_id = articles.id)",
    retryable: true,
  ).as("has_discussion_lock")
  HAS_CONTEXT_NOTES_PROJECTION = Arel.sql(
    "EXISTS (SELECT 1 FROM context_notes WHERE context_notes.article_id = articles.id)",
    retryable: true,
  ).as("has_context_notes")
  # Project the authoritative spam-role check onto the article lookup so public access
  # control never depends on cached_role_names while still avoiding eager-loading roles.
  AUTHOR_IS_SPAM_PROJECTION = Arel.sql(
    "EXISTS (SELECT 1 FROM users_roles INNER JOIN roles ON roles.id = users_roles.role_id " \
    "WHERE users_roles.user_id = articles.user_id AND roles.name = 'spam' " \
    "AND roles.resource_type IS NULL AND roles.resource_id IS NULL)",
    retryable: true,
  ).as("author_is_spam")
  # Project the author's brand_color1 onto the article lookup so _sticky_nav can compute
  # sidebar colors without eager-loading the full users_settings row on every article show.
  AUTHOR_BRAND_COLOR_PROJECTION = Arel.sql(
    "(SELECT users_settings.brand_color1 FROM users_settings " \
    "WHERE users_settings.user_id = articles.user_id LIMIT 1)",
    retryable: true,
  ).as("author_brand_color1")
  ARTICLE_SHOW_PROJECTIONS = [
    LONG_MARKDOWN_PROJECTION,
    HAS_DISCUSSION_LOCK_PROJECTION,
    HAS_CONTEXT_NOTES_PROJECTION,
    AUTHOR_IS_SPAM_PROJECTION,
    AUTHOR_BRAND_COLOR_PROJECTION,
    BillboardsController::ADJACENT_SPONSORS_PERMITTED,
  ].freeze
  # Project the authoritative spam/suspended role checks onto the user profile lookup so
  # access control and robots meta tags avoid eager-loading users_roles/roles on every view,
  # while users_settings loads lazily only on the ~4% header fragment cache miss.
  USER_PROFILE_IS_SPAM_PROJECTION = Arel.sql(
    "EXISTS (SELECT 1 FROM users_roles INNER JOIN roles ON roles.id = users_roles.role_id " \
    "WHERE users_roles.user_id = users.id AND roles.name = 'spam' " \
    "AND roles.resource_type IS NULL AND roles.resource_id IS NULL)",
    retryable: true,
  ).as("user_is_spam")
  USER_PROFILE_IS_SUSPENDED_PROJECTION = Arel.sql(
    "EXISTS (SELECT 1 FROM users_roles INNER JOIN roles ON roles.id = users_roles.role_id " \
    "WHERE users_roles.user_id = users.id AND roles.name = 'suspended' " \
    "AND roles.resource_type IS NULL AND roles.resource_id IS NULL)",
    retryable: true,
  ).as("user_is_suspended")
  UNRENDERED_COMMENT_COLUMNS = %w[body_markdown semantic_embedding].freeze

  before_action :authenticate_user!, except: %i[index show custom_domain_index custom_domain_show]
  before_action :set_cache_control_headers, only: %i[index show custom_domain_index custom_domain_show]
  before_action :set_user_limit, only: %i[index show custom_domain_index custom_domain_show]
  before_action :redirect_to_lowercase_username, only: %i[index]

  rescue_from ArgumentError, with: :bad_request

  def index
    @page = page_number_param
    return handle_user_or_organization_or_podcast_or_page_index if params[:username]

    handle_base_index
  end

  def custom_domain_index
    @page = page_number_param
    @organization = request.env["forem.custom_domain_org"] || Organization.find_by(custom_domain: request.host&.downcase)
    not_found unless @organization

    handle_organization_index
  end

  def custom_domain_show
    @story_show = true
    @organization = request.env["forem.custom_domain_org"] || Organization.find_by(custom_domain: request.host&.downcase)
    not_found unless @organization
    not_found if params[:org_slug].present? && params[:org_slug] != @organization.slug

    @article = Article.includes(user: :profile)
      .select(*(Article.column_names - UNRENDERED_ARTICLE_COLUMNS), *ARTICLE_SHOW_PROJECTIONS)
      .find_by(slug: params[:slug], organization_id: @organization.id)&.decorate
    if @article
      previous_subforem_id = RequestStore.store[:subforem_id]
      if @article.subforem_id.present? && !Subforem.disabled_by_env?
        RequestStore.store[:subforem_id] = @article.subforem_id
      end
      begin
        handle_article_show
      ensure
        RequestStore.store[:subforem_id] = previous_subforem_id
      end
    elsif FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[@organization]) &&
        (@org_page = @organization.pages.non_embed_html.find_by(slug: "#{@organization.slug}/#{params[:slug]}"))
      params[:page_suffix] = params[:slug]
      request.env["forem.custom_domain_page_suffix"] = params[:slug]
      handle_organization_index
      return if performed?
      render "stories/index"
    else
      not_found
    end
  end

  def show
    @story_show = true
    path = "/#{params[:username].downcase}/#{params[:slug]}"
    # Story cards still need the serialized author/organization snapshots.
    # The page never reads the embedding or search document, so skip those payloads.
    if (@article = Article.includes(:organization, user: :profile)
        .select(*(Article.column_names - UNRENDERED_ARTICLE_COLUMNS), *ARTICLE_SHOW_PROJECTIONS)
        .find_by(path: path)&.decorate)
      handle_article_show
    # The slug fallback only redirects or 404s, so skip hydrating the heavy body/embedding columns.
    elsif (@article = Article.select(:id, :path, :organization_id).find_by(slug: params[:slug])&.decorate)
      handle_possible_redirect
    elsif (@podcast = Podcast.available.find_by(slug: params[:username]))
      @episode = @podcast.podcast_episodes.available.find_by!(slug: params[:slug])
      handle_podcast_show
    elsif (@page = Page.non_embed_html.find_by(slug: "#{params[:username]}/#{params[:slug]}", is_top_level_path: true))
      handle_page_display
    else
      not_found
    end
  end

  private

  # for spam content we need to remove cache control headers to access current_user to check admin access
  # so that admins could have access to spam articles and profiles
  def check_admin_access
    unset_cache_control_headers if user_signed_in?
    is_admin = user_signed_in? && current_user&.any_admin?
    not_found unless is_admin
  end

  def set_user_limit
    @user_limit = 50
  end

  def assign_hero_banner
    @hero_billboard = Billboard.for_display(area: "home_hero", user_signed_in: user_signed_in?)
  end

  def assign_upcoming_events
    return unless Events::UpcomingSidebarEvents.enabled_for?(user: nil)

    result = Events::UpcomingSidebarEvents.call(
      stream_embed_checker: ->(event) { helpers.sidebar_event_stream_embed_url(event).present? },
    )
    @upcoming_events = result.events
    @featured_live_stream = result.featured_live_stream
    @has_more_upcoming_events = result.has_more
  end

  def assign_hero_html
    return if Campaign.current.hero_html_variant_name.blank?

    @hero_area = HtmlVariant.relevant.select(:name, :html)
      .find_by(group: "campaign", name: Campaign.current.hero_html_variant_name)
    @hero_html = @hero_area&.html
  end

  def get_latest_campaign_articles
    @campaign_articles_count = Campaign.current.count
    @latest_campaign_articles = Campaign.current.plucked_article_attributes
  end

  def redirect_to_changed_username_profile
    potential_username = params[:username].tr("@", "").downcase
    user_or_org = User.where("old_username = ? OR old_old_username = ?", potential_username, potential_username)
                      .where.not(username: potential_username)
                      .order(profile_updated_at: :desc)
                      .first ||
      Organization.where("old_slug = ? OR old_old_slug = ?", potential_username, potential_username)
                  .where.not(slug: potential_username)
                  .order(updated_at: :desc)
                  .first
    if user_or_org.present? && !user_or_org.decorate.fully_banished?
      surrogate_keys = user_or_org.is_a?(User) ? user_or_org.profile_cache_keys : [user_or_org.record_key]
      set_surrogate_key_header(*surrogate_keys)
      redirect_permanently_to(user_or_org.path)
    else
      not_found
    end
  end

  def handle_possible_redirect
    if @article.organization
      set_surrogate_key_header(@article.record_key, @article.organization.record_key)
      redirect_permanently_to(@article.path)
      return
    end

    potential_username = params[:username].tr("@", "").downcase
    @user = User.where("old_username = ? OR old_old_username = ?", potential_username, potential_username)
                .where.not(username: potential_username)
                .order(profile_updated_at: :desc)
                .first
    # Only existence matters here, so probe the (slug, user_id) index instead of hydrating the full row.
    if @user&.articles&.exists?(slug: params[:slug])
      set_surrogate_key_header(@article.record_key, *@user.profile_cache_keys)
      redirect_permanently_to(Addressable::URI.parse("/#{@user.username}/#{params[:slug]}").path)
      return
    end

    not_found
  end

  def handle_user_or_organization_or_podcast_or_page_index
    if (@user = find_profile_user(params[:username]))
      handle_user_index
    elsif (@organization = Organization.find_by(slug: params[:username]))
      handle_organization_index
    elsif (@page = Page.non_embed_html.find_by(slug: params[:username], is_top_level_path: true))
      handle_page_display
    elsif (@podcast = Podcast.available.find_by(slug: params[:username]))
      handle_podcast_index
    else
      redirect_to_changed_username_profile
    end
  end

  def handle_page_display
    not_found if @page.embed_html?
    if FeatureFlag.exist?(@page.feature_flag_name)
      unset_cache_control_headers
      response.headers["Cache-Control"] = "private, no-store"
      return render_private_not_found unless FeatureFlag.accessible?(@page.feature_flag_name, current_user)
    end
    set_surrogate_key_header "show-page-#{@page.slug}", @page.organization&.record_key

    redirect_page_if_different_subforem
    return if performed?

    if @page.redirect_to_url.present?
      redirect_options = { status: :moved_permanently }
      redirect_options[:allow_other_host] = true if @page.redirect_to_url.start_with?("http://", "https://")
      redirect_to @page.redirect_to_url, **redirect_options
      return
    end

    @story_show = true

    if @page.template == "json"
      render json: @page.body_json
    elsif agent_page_request?
      render_agent_page(AgentPages::Builders::PageBuilder.build(page: @page, canonical_url: canonical_agent_url))
    else
      render template: "pages/show"
    end
  end

  def handle_base_index
    @home_page = true
    if agent_page_request?
      unset_cache_control_headers
      assign_feed_stories(anonymous: true)
      return render_agent_page(
        AgentPages::Builders::FeedBuilder.build(
          stories: @stories,
          canonical_url: canonical_agent_url,
          pinned_article: @pinned_article,
          featured_story: @featured_story,
          page: @page,
          timeframe: params[:timeframe],
          feed_type: params[:feed_type],
        ),
      )
    end

    unless user_signed_in?
      assign_feed_stories # Feed fetched async for signed-in users
      assign_upcoming_events
    end
    assign_hero_banner
    assign_hero_html
    assign_podcasts
    get_latest_campaign_articles if Campaign.current.show_in_sidebar?

    set_base_index_surrogate_keys
    set_cache_control_headers(60,
                              stale_while_revalidate: 60,
                              stale_if_error: 86_400)

    render template: "articles/index"
  end

  def set_base_index_surrogate_keys
    if params[:timeframe].in?(Timeframe::FILTER_TIMEFRAMES)
      set_surrogate_key_header "main_app_home_page", "stories-top-#{params[:timeframe]}", *@stories&.map(&:record_key)
    elsif params[:timeframe].in?([Timeframe::LATEST_TIMEFRAME, "latest_less_filtered"])
      set_surrogate_key_header "main_app_home_page", "stories-latest", *@stories&.map(&:record_key)
    else
      set_surrogate_key_header "main_app_home_page"
    end
  end

  def pinned_article
    @pinned_article ||= PinnedArticle.get
  end

  def featured_story
    @featured_story ||= Articles::Feeds::FindFeaturedStory.call(@stories)
  end

  def handle_podcast_index
    @podcast_index = true
    @list_of = "podcast-episodes"
    @podcast_episodes = @podcast.podcast_episodes
      .reachable.order(published_at: :desc).page(params[:page]).per(30)
    if agent_page_request?
      return render_agent_page(
        AgentPages::Builders::PodcastBuilder.build_index(podcast: @podcast, episodes: @podcast_episodes),
      )
    end

    set_surrogate_key_header "podcast_episodes", @podcast.record_key, "podcasts/#{@podcast.slug}",
                             *@podcast_episodes.map(&:record_key)
    render template: "podcast_episodes/index"
  end

  def authorize_oss_preview
    unset_cache_control_headers
    response.headers.delete("Surrogate-Key")
    response.headers.delete("Surrogate-Control")
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    response.headers["Referrer-Policy"] = "no-referrer"
    preview_allowed = params[:preview_token].present? &&
      FeatureFlag.enabled?(:oss_claim_preview_bar) &&
      Organizations::PreviewTokenVerifier.allowed_org?(@organization.slug)
    return head :not_found unless preview_allowed
    return head :not_found if params[:page_suffix].present? || params[:mode] == "all-posts" || agent_page_request?

    @oss_preview_claims = Organizations::PreviewTokenVerifier.verify(
      params[:preview_token],
      secret: ENV.fetch("OSS_PREVIEW_TOKEN_SECRET", nil),
      expected_org_slug: @organization.slug,
    )
    @oss_preview_token = params[:preview_token]
  rescue Organizations::PreviewTokenVerifier::WrongOrganization
    head :forbidden
  rescue Organizations::PreviewTokenVerifier::InvalidToken
    head :unauthorized
  end

  def handle_organization_index
    @user = @organization
    pinned = ENV.fetch("OSS_PREVIEW_ORG_SLUGS", "").split(",").map(&:strip).include?(@organization.slug)
    if pinned || params.key?(:preview_token)
      authorize_oss_preview
    else
      set_surrogate_key_header @organization.record_key

      redirect_if_organization_view_param
      return if performed?

      redirect_organization_to_custom_domain_if_needed
    end
    return if performed?

    main_page = @organization.main_page
    has_readme = main_page.present? && FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[@organization])
    @org_page = nil
    if params[:page_suffix].present?
      if FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[@organization])
        @org_page = @organization.pages.non_embed_html.find_by(slug: "#{@organization.slug}/#{params[:page_suffix]}")
      end
      not_found if @org_page.nil?
    elsif has_readme && params[:mode] != "all-posts"
      @org_page = main_page
    end
    is_readme = @org_page.present?
    if @oss_preview_claims
      return head :not_found unless is_readme
    else
      set_surrogate_key_header @organization.record_key, ("show-page-#{@org_page.slug}" if is_readme)
    end
    @pinned_stories = if is_readme
                        Article.none
                      else
                        @organization.articles.published.from_subforem.full_posts
                          .where(id: @organization.profile_pins.select(:pinnable_id))
                          .limited_column_select.order(published_at: :desc).decorate
                      end
    @stories = ArticleDecorator.decorate_collection(@organization.articles.published.from_subforem
      .limited_column_select
      .where.not(id: @pinned_stories.map(&:id))
      .order(published_at: :desc).page(@page).per(8))
    unless is_readme
      preload_context_notes(@pinned_stories + @stories)
      preload_reaction_counts(@pinned_stories + @stories)
    end
    @organization_article_index = !is_readme

    # Anti-spam/visibility guard: apply for both README and non-README views
    user_score = @organization.active_users.sum(:score)
    if !user_signed_in? && user_score.negative? && (@pinned_stories + @stories).sum(&:score) <= 0
      not_found
    end

    unless is_readme
      # Get active users ordered by badge achievements
      # For find_each_respecting_scope compatibility, we get ordered IDs first (with order column in select)
      # then create a relation that preserves that order when .ids is called
      # This avoids the DISTINCT/ORDER BY conflict when find_each_respecting_scope calls .ids
      ordered_user_data = @organization.active_users
                                       .select("users.id, users.badge_achievements_count")
                                       .order(Arel.sql("users.badge_achievements_count DESC NULLS LAST, users.id ASC"))
                                       .pluck(:id, :badge_achievements_count)
      ordered_user_ids = ordered_user_data.map(&:first)

      # Create a relation that preserves the order when .ids is called by find_each_respecting_scope
      # The limit applied in the view will be respected by checking the relation's limit_value
      @organization_users = User.where(id: ordered_user_ids).extending(Module.new do
        ids_array = ordered_user_ids.dup # Capture in closure
        define_method :ids do
          # Return IDs in the order they were provided, preserving the badge_achievements_count ordering
          # This is called by in_batches_respecting_scope to get all IDs before batching
          # Check if a limit was applied to this relation and respect it
          # limit_value is available on ActiveRecord::Relation
          limit = limit_value
          if limit
            ids_array.take(limit)
          else
            ids_array
          end
        end
      end)
    end

    redirect_if_inactive_in_subforem_for_organization unless @oss_preview_claims
    return if performed?

    set_organization_json_ld unless internal_navigation? || user_signed_in?

    @cover_image_url = @organization.cover_image_url if @organization.cover_image.present?

    if agent_page_request?
      return render_agent_page(
        AgentPages::Builders::OrganizationBuilder.build(
          organization: @organization,
          org_page: @org_page,
          pinned_stories: @pinned_stories,
          stories: @stories,
          canonical_url: canonical_agent_url,
        ),
      )
    end

    if is_readme
      @readme_html = @org_page.processed_html
      @org_readme_show = true
      render template: "organizations/show_readme"
    else
      render template: "organizations/show"
    end
  end

  def handle_user_index
    @user ||= find_profile_user(params[:username])
    unless @user
      redirect_to_changed_username_profile
      return
    end
    not_found if @user.username.include?("spam_") && @user.decorate.fully_banished?
    not_found unless @user.registered

    @user_is_spam = resolve_user_profile_role(@user, :user_is_spam, :spam?)
    @user_is_suspended = resolve_user_profile_role(@user, :user_is_suspended, :suspended?)
    @user_is_spam_or_suspended = @user_is_spam || @user_is_suspended
    check_admin_access if @user_is_spam

    if !user_signed_in? && (@user_is_suspended && @user.has_no_published_content?)
      not_found
    end
    set_surrogate_key_header(*@user.profile_cache_keys)

    assign_user_comments
    assign_user_stories
    @list_of = "articles"
    redirect_if_view_param
    return if performed?

    redirect_if_inactive_in_subforem_for_user
    return if performed?

    assign_user_github_repositories

    @profile = @user&.profile&.decorate || Profile.create(user: @user)&.decorate

    if agent_page_request?
      return render_agent_page(
        AgentPages::Builders::UserBuilder.build(
          user: @user,
          profile: @profile,
          pinned_stories: @pinned_stories,
          stories: @stories,
        ),
      )
    end

    set_user_json_ld unless internal_navigation? || user_signed_in?

    render template: "users/show"
  end

  def handle_podcast_show
    set_surrogate_key_header @episode.record_key, @podcast.record_key, "podcasts/#{@podcast.slug}"
    @episode = @episode.decorate
    if agent_page_request?
      return render_agent_page(
        AgentPages::Builders::PodcastBuilder.build_episode(podcast: @podcast, episode: @episode),
      )
    end

    @podcast_episode_show = true
    @comments_to_show_count = 25
    @comment = Comment.new
    render template: "podcast_episodes/show"
    nil
  end

  def redirect_if_view_param
    redirect_to admin_user_path(@user.id) if REDIRECT_VIEW_PARAMS.include?(params[:view])
  end

  def redirect_if_organization_view_param
    redirect_to admin_organization_path(@organization.id) if REDIRECT_VIEW_PARAMS.include?(params[:view])
  end

  def redirect_if_inactive_in_subforem_for_user
    return if Subforem.disabled_by_env?
    return if RequestStore.store[:default_subforem_id].blank?
    return unless RequestStore.store[:subforem_id] != RequestStore.store[:default_subforem_id] &&
      @comments.none? &&
      @pinned_stories.none? &&
      @stories.none?

    default_domain = RequestStore.store[:default_subforem_domain] || Subforem.cached_default_domain
    return if default_domain.blank?

    redirect_to URL.url(@user.username, default_domain), allow_other_host: true, status: :moved_permanently
  end

  def redirect_if_inactive_in_subforem_for_organization
    return if Subforem.disabled_by_env?
    return if RequestStore.store[:default_subforem_id].blank?
    return if @org_page.present?
    return if request.env["forem.custom_domain_org"].present?
    return unless RequestStore.store[:subforem_id] != RequestStore.store[:default_subforem_id] &&
      @pinned_stories.none? &&
      @stories.none?

    default_domain = RequestStore.store[:default_subforem_domain] || Subforem.cached_default_domain
    return if default_domain.blank?

    redirect_to URL.url(@organization.slug, default_domain), allow_other_host: true, status: :moved_permanently
  end

  def redirect_if_appropriate
    if should_redirect_to_subforem?(@article)
      redirect_to URL.article(@article), allow_other_host: true, status: :moved_permanently
    end
    redirect_to admin_article_path(@article.id) if params[:view] == "moderate"
  end

  def handle_article_show
    assign_article_show_variables
    return if performed?

    if !@article.published || @article.scheduled?
      unset_cache_control_headers
      response.headers["Cache-Control"] = "private, no-cache, no-store, must-revalidate"
      response.headers["Pragma"] = "no-cache"
      response.headers["Expires"] = "0"
    else
      user_keys = @article.user&.profile_identity_cache_keys
      set_surrogate_key_header(@article.record_key, *user_keys, @article.organization&.record_key)
    end

    redirect_if_appropriate
    return if performed?

    redirect_article_to_custom_domain_if_needed
    return if performed?

    if agent_page_request?
      return render_agent_page(
        AgentPages::Builders::ArticleBuilder.build(
          article: @article,
          comments_count: @comments_count,
          collection_articles: @collection_articles,
        ),
      )
    end

    render template: "articles/show"
  end

  def assign_feed_stories(anonymous: false)
    signed_in_feed = !anonymous && user_signed_in?
    if params[:timeframe].in?(Timeframe::FILTER_TIMEFRAMES)
      @stories = Articles::Feeds::Timeframe.call(params[:timeframe])
    elsif params[:feed_type] == "curated"
      @stories = Articles::Feeds::Curated.call(page: @page)
    elsif params[:timeframe] == "latest_less_filtered"
      @stories = Articles::Feeds::Latest.call(page: @page)
    elsif params[:timeframe] == Timeframe::LATEST_TIMEFRAME
      base_relation = Articles::Feeds::Latest.call(minimum_score: Settings::UserExperience.home_feed_minimum_score, page: @page)
      score_minimum = Settings::UserExperience.index_minimum_score
      if signed_in_feed
        unset_cache_control_headers
        response.headers["Cache-Control"] = "private, no-store"
      end
      author_id = (signed_in_feed ? current_user&.id : nil) || -1
      @stories = base_relation.where("articles.score >= ? OR articles.user_id = ?", score_minimum, author_id)
    else
      @default_home_feed = true
      feed = Articles::Feeds::LargeForemExperimental.new(page: @page, tag: params[:tag])
      @featured_story, @stories = feed.featured_story_and_default_home_feed(user_signed_in: signed_in_feed)
      @stories = @stories.to_a
      @stories = @stories.reject { |article| article.title == "[Boost]" }
    end

    @pinned_article = pinned_article&.decorate
    @featured_story = (featured_story || Article.new)&.decorate

    @stories = ArticleDecorator.decorate_collection(@stories)
    # Featured and pinned last: the feed renders those instances, not their @stories duplicates.
    feed_stories = [*@stories, @featured_story, @pinned_article].compact
    preload_context_notes(feed_stories)
    preload_reaction_counts(feed_stories)
    preload_organizations(feed_stories) unless signed_in_feed
  end

  def assign_article_show_variables
    if permission_denied?
      if user_signed_in?
        unset_cache_control_headers
        if can_edit_article?
          redirect_to_preview
          return
        end
      end
      not_found
    end

    not_found unless @article.user

    @user_is_spam = resolve_author_is_spam(@article)
    check_admin_access if @user_is_spam

    @pinned_article_id = PinnedArticle.id

    @article_show = true

    @discussion_lock = resolve_article_discussion_lock(@article)
    @user = @article.user
    @organization = @article.organization
    @actor_colors = resolve_article_actor_colors(@article)
    @comments_order = fetch_sort_order

    @comments_count = Comments::Count.call(@article)

    if @article.collection
      @collection = @article.collection
      # Collection#path reads collection.user.username; reuse the already-loaded author when it matches.
      @collection.association(:user).target = @user if @collection.user_id == @user.id

      # we need to make sure that articles that were cross posted after their
      # original publication date appear in the correct order in the collection,
      # considering non cross posted articles with a more recent publication date
      @collection_articles = @article.collection.articles
        .published.from_subforem
        .select(:id, :path, :title, :slug, :published_at, :crossposted_at, :user_id, :organization_id, :cached_tag_list, :subforem_id, :main_image)
        .order(Arel.sql("COALESCE(articles.crossposted_at, articles.published_at) ASC"))
    end

    @comments_to_show_count = @article.cached_tag_list_array.include?("discuss") ? 50 : 30
    @comments_to_show_count = 10 unless user_signed_in?
    set_article_json_ld unless internal_navigation? || user_signed_in?
    @comment = Comment.new(body_markdown: @article&.comment_template)
    @context_note = resolve_article_context_note(@article)
    @article_notices = resolve_article_notices(@article)
  end

  def redirect_to_preview
    unset_cache_control_headers
    response.headers["Cache-Control"] = "private, no-cache, no-store, must-revalidate"
    response.headers["Pragma"] = "no-cache"
    response.headers["Expires"] = "0"

    params_hash = request.query_parameters.merge("preview" => @article.password)
    redirect_to "#{request.path}?#{params_hash.to_query}", status: :found
  end

  def can_edit_article?
    return false unless user_signed_in?

    record = @article.respond_to?(:to_model) ? @article.to_model : @article
    policy(record).edit?
  rescue Pundit::NotAuthorizedError, Pundit::NotDefinedError
    false
  end

  def permission_denied?
    (!@article.published || @article.scheduled?) && params[:preview] != @article.password
  end

  def assign_user_comments
    comment_count = helpers.comment_count(params[:view])
    @comments = []
    @user_profile_comments_count = 0
    return unless @user.comments_count.positive?

    @user_profile_comments = user_profile_comments
    @user_profile_comments_count = @user_profile_comments.count
    return unless user_signed_in? && @user_profile_comments_count.positive?

    # Force index_comments_on_user_id instead of a backward scan on index_comments_on_created_at
    # across the entire comments table when fetching a user's recent profile comments.
    @comments = @user_profile_comments
      .select(Comment.column_names - UNRENDERED_COMMENT_COLUMNS)
      .order(Arel.sql("(comments.created_at + INTERVAL '0 seconds') DESC"))
      .limit(comment_count)
      .to_a
    ActiveRecord::Associations::Preloader.new(
      records: @comments,
      associations: :commentable,
      scope: Article.select(:id, :title, :published),
    ).call
  end

  def user_profile_comments
    @user.comments.good_quality.where(deleted: false)
      .joins("INNER JOIN articles ON articles.id = comments.commentable_id AND comments.commentable_type = 'Article'")
      .merge(Article.from_subforem)
      .merge(Article.published)
  end

  def assign_user_stories
    @pinned_stories = []
    @stories = []
    return unless @user.articles_count.positive?

    # Profile stories are full posts only, and the story card reads processed_html just for
    # status posts (Article#body_preview), so skip loading that large column for up to 60 rows.
    @pinned_stories = Article.published.from_subforem.full_posts.where(id: @user.profile_pins.select(:pinnable_id))
      .minimal_feed_column_select
      .order(published_at: :desc).decorate
    @stories = ArticleDecorator.decorate_collection(@user.articles.published.from_subforem.full_posts
      .minimal_feed_column_select
      .where.not(id: @pinned_stories.map(&:id))
      .order(published_at: :desc).page(@page).per(user_signed_in? ? 2 : SIGNED_OUT_RECORD_COUNT))
    preload_context_notes(@pinned_stories + @stories)
    preload_reaction_counts(@pinned_stories + @stories)
    preload_organizations(@pinned_stories + @stories) unless user_signed_in?
  end

  # Signed-out renders go through URL.article, which reads each org story's
  # organization (custom domain check); batch those into one query.
  def preload_organizations(stories)
    ActiveRecord::Associations::Preloader.new(
      records: stories.map(&:object).select(&:organization_id), associations: :organization,
    ).call
  end

  # articles/_single_story calls `story.context_notes.first` per story. Preload them in one
  # query, ordered by id so `.first` picks the same note as the unloaded association would.
  def preload_context_notes(stories)
    ActiveRecord::Associations::Preloader.new(
      records: stories.map(&:object), associations: :context_notes, scope: ContextNote.order(:id),
    ).call
  end

  # articles/_single_story reads public_reaction_categories for every story with reactions;
  # fetch those cached counts in one round-trip instead of one cache.get per story.
  def preload_reaction_counts(stories)
    Article.preload_reaction_counts_for_reactable(
      stories.map(&:object).select { |story| story.public_reactions_count.positive? },
    )
  end

  # users/_github_repositories_area only reads these columns, so skip the large
  # YAML-serialized info_hash blob (and the rest of the row) when loading repos.
  def assign_user_github_repositories
    @github_repositories = @user.github_repos.featured
      .select(:id, :name, :description, :url, :language, :stargazers_count, :fork)
  end

  def assign_podcasts
    return unless user_signed_in?

    @podcast_episodes = PodcastEpisode
      .includes(:podcast)
      .order(published_at: :desc)
      .where("published_at > ?", 24.hours.ago)
      .select(:slug, :title, :podcast_id, :image)
  end

  def redirect_to_lowercase_username
    return unless params[:username]&.match?(/[[:upper:]]/)

    redirect_permanently_to(action: :index, username: params[:username].downcase)
  end

  def set_user_json_ld
    # For more info on structuring data with JSON-LD,
    # please refer to this link: https://moz.com/blog/json-ld-for-beginners
    user_url = URL.user(@user)
    image_url = @user.profile_image_url_for(length: 320)
    description = @user.decorate.profile_summary

    native = native_user_json_ld(user_url, image_url, description)
    @user_json_ld = native || legacy_build_user_json_ld(user_url, image_url, description)
  end

  def native_user_json_ld(user_url, image_url, description)
    return unless native_json_ld_encoder_active?

    json = ForemNative.serialize_user_json_ld(
      user_url,
      @user.twitter_username,
      @user.github_username,
      @user&.profile&.website_url,
      image_url,
      @user.name,
      description,
      escape_html_entities: ActiveSupport::JSON::Encoding.escape_html_entities_in_json,
    )
    ForemNative::PreEncodedJson.new(json) if json
  end

  def legacy_build_user_json_ld(user_url, image_url, description)
    {
      "@context": "http://schema.org",
      "@type": "Person",
      mainEntityOfPage: {
        "@type": "WebPage",
        "@id": user_url
      },
      url: user_url,
      sameAs: user_same_as,
      image: image_url,
      name: @user.name,
      description: description
    }.compact_blank
  end

  def set_article_json_ld
    comments_tree = nil
    @article_json_ld = native_article_json_ld { |tree| comments_tree = tree } ||
      build_article_json_ld(comments_tree: comments_tree)
  end

  def native_article_json_ld(&on_comments_tree)
    return unless native_json_ld_encoder_active?

    edited_at_sec = json_ld_utc_epoch_sec(@article.edited_at)
    return if edited_at_sec == :invalid

    article_url = URL.article(@article)
    author_url = URL.user(@user)
    roots, replies = native_article_json_ld_comments(author_url, &on_comments_tree)
    return if roots == :invalid

    article_fields = [
      @article.id,
      article_url,
      seo_optimized_images,
      Settings::Community.community_name.to_s,
      ApplicationController.helpers.optimized_image_url(
        Settings::General.logo_png, width: 192, fetch_format: "png"
      ),
      @article.title,
      author_url,
      @user.name,
      @article.published_timestamp,
      edited_at_sec,
      @comments_count,
      @comments_count.positive? ? @article.processed_html_final : nil,
      @article.public_reactions_count,
    ]
    json = ForemNative.serialize_article_json_ld(
      article_fields, roots, replies,
      escape_html_entities: ActiveSupport::JSON::Encoding.escape_html_entities_in_json
    )
    ForemNative::PreEncodedJson.new(json) if json
  end

  def native_article_json_ld_comments(author_url)
    return [nil, nil] unless @comments_count.positive?

    comments_tree = @article.comment_tree(limit: 10, order: "top", include_negative: false)
    yield comments_tree if block_given?
    return [nil, nil] if comments_tree.empty?

    user_urls = { @user.id => author_url }
    roots = []
    replies = []
    comments_tree.each do |root_comment, sub_comments|
      return [:invalid, nil] unless append_json_ld_comment(roots, root_comment, user_urls, sub_comments.size)

      sub_comments.each_key do |reply|
        return [:invalid, nil] unless append_json_ld_comment(replies, reply, user_urls)
      end
    end
    [roots, replies]
  end

  def append_json_ld_comment(target, comment, user_urls, reply_count = nil)
    created_sec = json_ld_utc_epoch_sec(comment.created_at)
    edited_sec = json_ld_utc_epoch_sec(comment.edited_at)
    return false if created_sec.nil? || created_sec == :invalid || edited_sec == :invalid

    comment_user = comment.user
    comment_author_url = if comment_user
                           user_urls[comment_user.id] ||= URL.user(comment_user)
                         else
                           URL.user(nil)
                         end
    target.push(
      comment.id,
      comment.processed_html_final,
      comment_user&.name,
      comment_author_url,
      created_sec,
      edited_sec,
      URL.comment(comment),
      comment.public_reactions_count,
      comment.ancestry,
    )
    target.push(reply_count) unless reply_count.nil?
    true
  end

  def native_json_ld_encoder_active?
    encoding = ActiveSupport::JSON::Encoding
    encoding.json_encoder == encoding::JSONGemEncoder
  end

  def json_ld_utc_epoch_sec(time)
    return if time.nil?
    return :invalid unless time.respond_to?(:utc?) && time.utc? && time.respond_to?(:tv_sec)

    time.tv_sec
  end

  def build_article_json_ld(comments_tree: nil)
    article_url = URL.article(@article)
    author_url = URL.user(@user)
    date_modified = @article.edited_at&.iso8601 || @article.published_timestamp
    json_ld = {
      "@context": "http://schema.org",
      "@type": "Article",
      mainEntityOfPage: {
        "@type": "WebPage",
        "@id": article_url
      },
      url: article_url,
      image: seo_optimized_images,
      publisher: {
        "@context": "http://schema.org",
        "@type": "Organization",
        name: Settings::Community.community_name.to_s,
        logo: {
          "@context": "http://schema.org",
          "@type": "ImageObject",
          url: ApplicationController.helpers.optimized_image_url(Settings::General.logo_png, width: 192,
                                                                                              fetch_format: "png"),
          width: "192",
          height: "192"
        }
      },
      headline: @article.title,
      author: {
        "@context": "http://schema.org",
        "@type": "Person",
        url: author_url,
        name: @user.name
      },
      datePublished: @article.published_timestamp,
      dateModified: date_modified
    }

    # Add discussion forum structured data if article has comments
    return json_ld unless @comments_count.positive?

    # Add main discussion forum posting for the article
    json_ld[:mainEntity] = {
      "@type": "DiscussionForumPosting",
      "@id": "#article-discussion-#{@article.id}",
      headline: @article.title,
      text: @article.processed_html_final,
      author: {
        "@type": "Person",
        name: @user.name,
        url: author_url
      },
      datePublished: @article.published_timestamp,
      dateModified: date_modified,
      url: article_url,
      interactionStatistic: [
        {
          "@type": "InteractionCounter",
          interactionType: "https://schema.org/CommentAction",
          userInteractionCount: @comments_count
        },
        {
          "@type": "InteractionCounter",
          interactionType: "https://schema.org/LikeAction",
          userInteractionCount: @article.public_reactions_count
        },
      ]
    }

    # Add comment structured data
    comments_data = fetch_comments_for_json_ld(comments_tree: comments_tree)
    return json_ld unless comments_data.any?

    json_ld[:mainEntity][:comment] = comments_data
    json_ld
  end

  def fetch_comments_for_json_ld(comments_tree: nil)
    # Fetch top-level comments with their nested replies
    comments_tree ||= @article.comment_tree(limit: 10, order: "top", include_negative: false)

    comments_data = []
    comments_tree.each do |root_comment, sub_comments|
      comment_data = build_comment_json_ld(root_comment)

      # Add nested replies
      if sub_comments.any?
        comment_data[:comment] = sub_comments.map { |comment, _| build_comment_json_ld(comment) }
      end

      comments_data << comment_data
    end

    comments_data
  end

  def build_comment_json_ld(comment)
    created_iso = comment.created_at.iso8601
    comment_data = {
      "@type": "Comment",
      "@id": "#comment-#{comment.id}",
      text: comment.processed_html_final,
      author: {
        "@type": "Person",
        name: comment&.user&.name,
        url: URL.user(comment&.user)
      },
      datePublished: created_iso,
      dateModified: comment.edited_at&.iso8601 || created_iso,
      url: URL.comment(comment),
      interactionStatistic: [
        {
          "@type": "InteractionCounter",
          interactionType: "https://schema.org/LikeAction",
          userInteractionCount: comment.public_reactions_count
        },
      ]
    }

    # Add parent comment reference if this is a reply
    if comment.ancestry.present?
      comment_data[:parentItem] = {
        "@type": "Comment",
        "@id": "#comment-#{comment.parent_id}"
      }
    end

    comment_data
  end

  def seo_optimized_images
    # This array of images exists for SEO optimization purposes.
    # For more info on this structure, please refer to this documentation:
    # https://developers.google.com/search/docs/data-types/article
    [
      ApplicationController.helpers.article_social_image_url(@article, width: 1080, height: 1080),
      ApplicationController.helpers.article_social_image_url(@article, width: 1280, height: 720),
      ApplicationController.helpers.article_social_image_url(@article, width: 1600, height: 900),
    ]
  end

  def set_organization_json_ld
    org_url = URL.organization(@organization)
    image_url = @organization.profile_image_url_for(length: 320)
    description = @organization.summary.presence || I18n.t("stories_controller.404_bio_not_found")

    native = native_organization_json_ld(org_url, image_url, description)
    @organization_json_ld = native || legacy_build_organization_json_ld(org_url, image_url, description)
  end

  def native_organization_json_ld(org_url, image_url, description)
    return unless native_json_ld_encoder_active?

    json = ForemNative.serialize_organization_json_ld(
      org_url,
      image_url,
      @organization.name,
      description,
      escape_html_entities: ActiveSupport::JSON::Encoding.escape_html_entities_in_json,
    )
    ForemNative::PreEncodedJson.new(json) if json
  end

  def legacy_build_organization_json_ld(org_url, image_url, description)
    {
      "@context": "http://schema.org",
      "@type": "Organization",
      mainEntityOfPage: {
        "@type": "WebPage",
        "@id": org_url
      },
      url: org_url,
      image: image_url,
      name: @organization.name,
      description: description
    }
  end

  def user_same_as
    # For further information on the sameAs property, please refer to this link:
    # https://schema.org/sameAs
    [
      @user.twitter_username.present? ? "https://twitter.com/#{@user.twitter_username}" : nil,
      @user.github_username.present? ? "https://github.com/#{@user.github_username}" : nil,
      @user&.profile&.website_url,
    ].compact_blank
  end

  def fetch_sort_order
    return params[:comments_sort] if Comment::VALID_SORT_OPTIONS.include? params[:comments_sort]

    "top"
  end

  def redirect_organization_to_custom_domain_if_needed
    return if user_signed_in? || embedded_view?
    return if @organization.custom_domain.blank?
    return if request.host&.downcase == @organization.custom_domain&.downcase
    return unless FeatureFlag.enabled?(:org_custom_domain, FeatureFlag::Actor.new(@organization))

    query_string = request.query_string.present? ? "?#{request.query_string}" : ""
    redirect_to "#{request.protocol}#{@organization.custom_domain}/#{query_string}",
                allow_other_host: true,
                status: :found
  end

  def redirect_article_to_custom_domain_if_needed
    return if user_signed_in?
    return unless @organization
    return if @organization.custom_domain.blank?
    return if request.host&.downcase == @organization.custom_domain&.downcase
    return unless FeatureFlag.enabled?(:org_custom_domain, FeatureFlag::Actor.new(@organization))

    query_string = request.query_string.present? ? "?#{request.query_string}" : ""
    redirect_to "#{request.protocol}#{@organization.custom_domain}/#{@article.slug}#{query_string}",
                allow_other_host: true,
                status: :found
  end

  def resolve_article_discussion_lock(article)
    record = article.object
    if record.has_attribute?(:has_discussion_lock) &&
        !ActiveModel::Type::Boolean.new.cast(record[:has_discussion_lock])
      record.association(:discussion_lock).target = nil
      return
    end

    article.discussion_lock
  end

  def resolve_article_context_note(article)
    record = article.object
    if record.has_attribute?(:has_context_notes) &&
        !ActiveModel::Type::Boolean.new.cast(record[:has_context_notes])
      record.association(:context_notes).target = []
      return
    end

    article.context_notes.first
  end

  def resolve_article_notices(article)
    return [] unless article.published? && !article.scheduled? && article.article_notices_count.positive?

    article.article_notices.display_order.includes(:owner).to_a
  end

  def resolve_author_is_spam(article)
    record = article.object
    return ActiveModel::Type::Boolean.new.cast(record[:author_is_spam]) if record.has_attribute?(:author_is_spam)

    article.user.spam?
  end

  def find_profile_user(username)
    User.includes(:profile)
      .select(User.arel_table[Arel.star], USER_PROFILE_IS_SPAM_PROJECTION, USER_PROFILE_IS_SUSPENDED_PROJECTION)
      .find_by(username: username.tr("@", ""))
  end

  def resolve_user_profile_role(user, attribute, fallback_predicate)
    return ActiveModel::Type::Boolean.new.cast(user[attribute]) if user.has_attribute?(attribute)

    user.public_send(fallback_predicate)
  end

  def resolve_article_actor_colors(article)
    return article.organization.decorate.enriched_colors if article.organization

    record = article.object
    return article.user.decorate.enriched_colors unless record.has_attribute?(:author_brand_color1)

    brand_color1 = record[:author_brand_color1]
    if brand_color1.blank?
      assigned = article.user.decorate.assigned_color
      { bg: assigned[:bg], text: assigned[:text] }
    else
      { bg: brand_color1, text: "#ffffff" }
    end
  end
end
