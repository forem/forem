module ApplicationHelper
  include StoryCardHelper
  include ForemSsrHelper

  LARGE_USERBASE_THRESHOLD = 1000

  # Edge-cached HTML is shared by every visitor in the same logged-in/logged-out bucket,
  # so it must never embed a per-session CSRF token. Client code gets the token from
  # /async_info/base_data instead.
  def token_tag(token = nil, form_options: {})
    return "" if RequestStore.store[:edge_caching_in_place]

    super
  end

  def csrf_meta_tags
    return if RequestStore.store[:edge_caching_in_place]

    super
  end

  # @return [Hash<String, String>] the key is the timeframe name and the corresponding is the
  #         translated label.
  def subtitles
    {
      "week" => I18n.t("helpers.application_helper.subtitle.week"),
      "month" => I18n.t("helpers.application_helper.subtitle.month"),
      "year" => I18n.t("helpers.application_helper.subtitle.year"),
      "infinity" => I18n.t("helpers.application_helper.subtitle.infinity"),
      "latest" => I18n.t("helpers.application_helper.subtitle.latest")
    }
  end

  # Provides a status string for HTML data attributes.
  #
  # @return [String] "logged-in" or "logged-out" depending on the requesting user's current signin
  #         status.
  def user_logged_in_status
    user_signed_in? ? "logged-in" : "logged-out"
  end

  def betterstack_js_errors_dsn
    ApplicationConfig["BETTER_STACK_JS_ERRORS_DSN"].presence
  end

  def betterstack_js_errors_enabled?
    betterstack_js_errors_dsn.present?
  end

  def betterstack_js_errors_environment
    ApplicationConfig["SENTRY_ENVIRONMENT"].presence
  end

  def honeybadger_js_api_key
    ApplicationConfig["HONEYBADGER_JS_API_KEY"].presence
  end

  def honeybadger_js_enabled?
    !betterstack_js_errors_enabled? && honeybadger_js_api_key.present?
  end

  # Provides a string for HTML data attributes; comprised of the response's Rails controller name
  # and action name.
  #
  # @return [String]
  def current_page
    "#{controller_name}-#{controller.action_name}"
  end

  # Answers the simple question "Should we show this link?"
  #
  # @param link [NavigationLink]
  #
  # @return [TrueClass] true when we should render the given link.
  # @return [FalseClass] false when we should **not** render the given link.
  def display_navigation_link?(link:)
    # This is a quick short-circuit; we already have the link. So don't bother asking the "Is this
    # feature enabled" question if the given link requires a logged in/out state
    # that doesn't match the user's current state.
    return false if link.display_to_logged_in? && !user_signed_in?
    return false if link.display_to_logged_out? && user_signed_in?
    return true if navigation_link_is_for_an_enabled_feature?(link: link)

    false
  end

  # @param link [NavigationLink]
  #
  # @note [@jeremyf] - making an assumption, namely that the only navigation oriented feature is the
  #                    Listing.  If this changes, adjust this method accordingly.  Normally I like to have method return
  def navigation_link_is_for_an_enabled_feature?(link:)
    listings_url = URL.url(try(:listings_path) || "/listings") # listings_path helper might eventually be removed too

    return false if listings_url == URL.url(link.url)

    true
  end

  # @return [String] a string conformant to HTML class attribute
  # @see ApplicationHelper#current_page defines the fallback
  #
  # @note This tests for the existence of two specific instance variables.
  #
  # rubocop:disable Rails/HelperInstanceVariable
  def view_class
    base_classes = if @podcast_episode_show # custom due to edge cases
                     "stories stories-show podcast_episodes-show"
                   elsif @story_show
                     "stories stories-show"
                   elsif @org_readme_show
                     "stories organizations-show-readme"
                   else
                     "#{controller_name} #{current_page}"
                   end
    base_classes += article_view_classes if @article&.class&.name&.start_with?("Article") # Article or ArticleDecorator
    base_classes += page_view_classes if @page&.class&.name&.start_with?("Page")
    base_classes
  end

  def article_view_classes
    base_classes = " #{@article.decorate.cached_tag_list_array.map { |tag| "articletag-#{tag}" }.join(' ')}"
    base_classes += " articleuser-#{@article.user_id}"
    base_classes += " articleorg-#{@article.organization_id}" if @article.organization_id
    base_classes
  end

  def page_view_classes
    return "" unless @page.slug.present?

    " pageslug-#{@page.slug.gsub('/', '__SLASH__')}"
  end

  # rubocop:enable Rails/HelperInstanceVariable

  # This function derives the appropriate "title" given the page_title.  Further it assigns the
  # `:title` content region.
  #
  # @param page_title [String] the proposed title
  # @return [String] the derived title based on method implementation.
  #
  # @note In addition to returning the derived title, this function will call
  #       {ActionView::Helpers::CaptureHelper#content_for} to set the `:title` "content" region.
  #
  # @see https://api.rubyonrails.org/classes/ActionView/Helpers/CaptureHelper.html#method-i-content_for
  #      API docs for `#content_for`
  # @see https://guides.rubyonrails.org/layouts_and_rendering.html#using-the-content-for-method
  #      Guide docs for `#content_for`
  def title(page_title)
    derived_title = if page_title.include?(community_name)
                      page_title
                    else
                      "#{page_title} - #{community_name}"
                    end
    content_for(:title) { derived_title }
    derived_title
  end

  # Derives a timeframe specific title based on the given parameters.
  #
  # @param page_title [String] the proposed title
  # @param timeframe [String] a timeframe
  # @param content_for [Boolean] when true, pass the derived title to the `#title` method.
  #
  # @see ApplicationHelper#subtitles `#subtitles` method for details around the timeframe.
  # @see ApplicationHelper#title `#title` method for details on how we convert this title.
  def title_with_timeframe(page_title:, timeframe:, content_for: false)
    if timeframe.blank? || subtitles[timeframe].blank?
      return content_for ? title(page_title) : page_title
    end

    title_text = I18n.t("helpers.application_helper.title_text", title: page_title,
                                                                 timeframe: subtitles.fetch(timeframe))
    content_for ? title(title_text) : title_text
  end

  # @param url [String, #presence]
  # @param width [Integer]
  # @param quality [Integer]
  # @param fetch_format [String]
  # @param random_fallback [Boolean]
  #
  # @return [String] if we have a URL or a fallback image
  # @return [NilClass] if there is no given URL nor a fallback image
  # @note This method uses different logic than {ApplicationHelper#optimized_image_tag}
  def optimized_image_url(url, width: 500, quality: 80, fetch_format: "auto", random_fallback: true)
    fallback_image = asset_path("#{rand(1..40)}.png") if random_fallback

    return unless (image_url = url.presence || fallback_image)

    normalized_url = ForemNative.normalize_url(image_url) || legacy_normalize_url(image_url)
    Images::Optimizer.call(normalized_url, width: width, quality: quality, fetch_format: fetch_format)
  end

  # @todo Should this use {ApplicationHelper#optimized_image_url} logic?
  def optimized_image_tag(image_url, optimizer_options: {}, image_options: {})
    image_options[:width] ||= optimizer_options[:width]
    image_options[:height] ||= optimizer_options[:height]
    updated_image_url = Images::Optimizer.call(image_url, **optimizer_options)

    image_tag(updated_image_url, image_options)
  end

  def cloud_cover_url(url, subforem_id = nil)
    subforem_id ||= RequestStore.store[:subforem_id]
    CloudCoverUrl.new(url, subforem_id).call
  end

  DEFAULT_TAG_COLORS = { background: "#d6d9e0", color: "#606570" }.freeze
  private_constant :DEFAULT_TAG_COLORS

  def tag_colors(tag)
    if tag.respond_to?(:bg_color_hex) && tag.respond_to?(:text_color_hex)
      colors = { background: tag.bg_color_hex, color: tag.text_color_hex }
      preloaded_tag_colors[tag.name] = colors if tag.respond_to?(:name) && tag.name.present?
      colors
    else
      tag_name = tag.respond_to?(:name) ? tag.name : tag.to_s
      preloaded_tag_colors[tag_name] ||=
        Rails.cache.fetch(tag_colors_cache_key(tag_name), expires_in: 5.hours) { find_tag_colors(tag_name) }
    end
  end

  # Reads the cached colors for every tag shown in a story list in one cache round-trip,
  # and batches any cache misses into a single Tag query instead of one per tag.
  def preload_tag_colors(stories)
    tag_names = Array(stories).compact.reject { |story| story.type_of == "status" }
      .flat_map(&:cached_tag_list_array).uniq - preloaded_tag_colors.keys
    return if tag_names.empty?

    names_by_key = tag_names.index_by { |tag_name| tag_colors_cache_key(tag_name) }
    missing_colors = nil
    colors_by_key = Rails.cache.fetch_multi(*names_by_key.keys, expires_in: 5.hours) do |key|
      missing_colors ||= find_tag_colors_by_name(tag_names)
      missing_colors[names_by_key[key]]
    end
    colors_by_key.each { |key, colors| preloaded_tag_colors[names_by_key[key]] = colors }
  end

  def any_enabled_auth_providers?
    authentication_enabled_providers.any?
  end

  def beautified_url(url)
    ForemNative.beautified_url(url) || legacy_beautified_url(url)
  end

  # JSON for a `<script type="application/ld+json">` block, identical to `data.to_json`. Article
  # JSON-LD embeds the rendered article and comment HTML, so ActiveSupport's whole-document
  # HTML-entity escaping passes are a measurable share of signed-out article renders.
  def structured_data_json(data)
    return data.json if data.is_a?(ForemNative::PreEncodedJson)

    native_structured_data_json(data) || legacy_structured_data_json(data)
  end

  def org_bg_or_white(org)
    org&.bg_color_hex ? org.bg_color_hex : "#ffffff"
  end

  def org_accent_on_white(color)
    return color if color.blank?

    expanded = expand_shorthand_hex(color)
    return expanded unless Color::Accessibility.new(expanded).low_contrast?

    # Even white becomes #737373 at 45% brightness, which clears 4.5:1 on white.
    Color::CompareHex.new([expanded]).brightness(0.45)
  rescue Color::Accessibility::InvalidColorError
    color
  end

  def org_brand_style(user)
    raw_bg = expand_shorthand_hex(user_colors(user)[:bg])
    light_bg = org_accent_on_white(raw_bg)
    style = org_brand_css_vars(Color::CompareHex.new([light_bg]))
    return style if light_bg == raw_bg

    "#{style} #{org_dark_brand_css_vars(Color::CompareHex.new([raw_bg]))}"
  end

  def sanitize_rendered_markdown(processed_html)
    return if processed_html.nil?

    sanitized = ForemNative.sanitize_rendered_markdown(processed_html.to_s)
    return sanitized.html_safe if sanitized # rubocop:disable Rails/OutputSafety

    ActionController::Base.helpers.sanitize processed_html,
                                            scrubber: RenderedMarkdownScrubber.new
  end

  def sanitized_sidebar(text)
    sanitized = ForemNative.sanitized_sidebar(text)
    return sanitized.html_safe if sanitized # rubocop:disable Rails/OutputSafety

    ActionController::Base.helpers.sanitize simple_format(text),
                                            tags: MarkdownProcessor::AllowedTags::SIDEBAR
  end

  def follow_button(followable, style = "full", classes = "")
    return if followable == Users::DeletedUser

    followable_type = followable.class_name
    user_follow = followable_type.include?("User") ? "follow-user" : "" # User or UserDecorator
    followable_name = followable.name

    tag.button(
      I18n.t("helpers.application_helper.follow.text.#{followable_type}",
             default: I18n.t("helpers.application_helper.follow.text.default")),
      name: :button,
      type: :button,
      data: {
        info: DataInfo.to_json(object: followable, className: followable_type, style: style)
      },
      class: "crayons-btn follow-action-button whitespace-nowrap #{classes} #{user_follow}",
      aria: {
        label: I18n.t("helpers.application_helper.follow.aria_label.#{followable_type}",
                      name: followable_name,
                      default: I18n.t("helpers.application_helper.follow.aria_label.default", type: followable_type,
                                                                                              name: followable_name)),
        pressed: "false"
      },
    )
  end

  def subscription_icon(user, modifier = nil)
    return unless user.respond_to?(:cached_base_subscriber?)
    return unless FeatureFlag.enabled?("subscriber_icon") && user.cached_base_subscriber?
    return image_tag("subscription-icon.png", class: "subscription-icon") if modifier == "no_link"

    link_to image_tag("subscription-icon.png",
                      alt: "Subscriber",
                      class: "subscription-icon"),
            "/++",
            style: "display: inline;"
  end

  def community_leader_icon(user)
    return unless FeatureFlag.enabled?(:community_favorites)
    return unless user.try(:cached_community_leader?)

    image_tag("community-leader-icon.svg",
              alt: t("views.leadership.icon.leader_alt"),
              class: "community-leader-icon")
  end

  def should_render_favorited_marker?(favoritable)
    return false unless favoritable.try(:favorited_by_user_id)
    return false unless FeatureFlag.enabled?(:community_favorites)

    true
  end

  def user_colors_style(user)
    "border: 2px solid #{user.decorate.darker_color}; \
    box-shadow: 5px 6px 0px #{user.decorate.darker_color}"
  end

  def user_colors(user)
    user.decorate.enriched_colors
  end

  def timeframe_check(given_timeframe)
    params[:timeframe] == given_timeframe
  end

  def list_path
    return "" if params[:tag].blank?

    "/t/#{params[:tag]}"
  end

  def community_name
    @community_name ||= Settings::Community.community_name
  end

  def release_adjusted_cache_key(path)
    release_footprint = ForemInstance.deployed_at
    return path if release_footprint.blank?

    "#{path}-#{params[:locale]}-#{release_footprint}-#{formatted_admin_action_taken_at}-#{RequestStore.store[:subforem_id]}"
  end

  def formatted_admin_action_taken_at
    admin_action = Settings::General.admin_action_taken_at
    admin_action.respond_to?(:rfc3339) ? admin_action.rfc3339 : admin_action.to_s
  end

  def social_media_constructed_url(social_media_type, handle)
    if social_media_type.to_s == "mastodon"
      handle
    elsif social_media_type.to_s == "twitter"
      "https://x.com/#{handle}"
    elsif social_media_type.to_s == "bluesky"
      "https://bsky.app/profile/#{handle}"
    elsif social_media_type.to_s == "linkedin"
      "https://www.linkedin.com/in/#{handle}"
    elsif social_media_type.to_s == "youtube"
      "https://www.youtube.com/@#{handle}"
    else
      "https://#{social_media_type}.com/#{handle}"
    end
  end

  def root_unless_default_subforem
    return if Subforem.disabled_by_env?

    if RequestStore.store[:subforem_id].present? && (RequestStore.store[:subforem_id] == RequestStore.store[:default_subforem_id])
      # Domain string instead of a record to avoid an uncached query on every logged-out render;
      # URL.url accepts either.
      Subforem.cached_default_domain
    elsif RequestStore.store[:subforem_id].present?
      Subforem.cached_root_domain
    end
  end

  def subforem_aware_sign_up_url(path_with_params)
    subforem = root_unless_default_subforem
    if subforem
      URL.url(path_with_params, subforem)
    else
      path_with_params
    end
  end

  def is_root_subforem?
    !Subforem.disabled_by_env? &&
      RequestStore.store[:subforem_id].present? &&
      RequestStore.store[:subforem_id] == RequestStore.store[:root_subforem_id]
  end

  def copyright_notice
    start_year = Settings::Community.copyright_start_year.to_s
    current_year = Time.current.year.to_s
    return start_year if current_year == start_year
    return current_year if start_year.strip.length < 4 # 978 is not a valid year!

    "#{start_year} - #{current_year}"
  end

  def collection_link(collection, size: nil, **kwargs)
    size ||= collection.articles.published.from_subforem.size
    size_string = I18n.t("views.articles.series.size", count: size)
    body = if collection.slug.present?
             I18n.t("views.articles.series.subtitle", slug: collection.slug,
                                                      size: size_string)
           else
             size_string
           end

    link_to body, collection.path, **kwargs
  end

  def contact_link(text: nil, additional_info: nil)
    email = ForemInstance.contact_email
    mail_to email, text || email, additional_info
  end

  def community_members_label
    Settings::Community.member_label.pluralize
  end

  def meta_keywords_default
    return if Settings::General.meta_keywords[:default].blank?

    tag.meta name: "keywords", content: Settings::General.meta_keywords[:default]
  end

  def meta_keywords_article(article_tags = nil)
    return if Settings::General.meta_keywords[:article].blank?

    content = if article_tags.present?
                "#{article_tags}, #{Settings::General.meta_keywords[:article]}"
              else
                Settings::General.meta_keywords[:article]
              end

    tag.meta name: "keywords", content: content
  end

  def meta_keywords_tag(tag_name)
    return if Settings::General.meta_keywords[:tag].blank?

    tag.meta name: "keywords", content: "#{Settings::General.meta_keywords[:tag]}, #{tag_name}"
  end

  def constructed_full_url(path, subforem_id)
    return path if Subforem.disabled_by_env? || subforem_id.blank?

    domain = Subforem.cached_id_to_domain_hash[subforem_id]
    return path if domain.blank?

    "#{URL.protocol}#{domain}#{path}"
  end

  def app_url(uri = nil)
    custom_org = (defined?(request) && request&.respond_to?(:env) ? request.env["forem.custom_domain_org"] : nil)
    if custom_org
      URL.url(uri, custom_org.custom_domain)
    else
      URL.url(uri, RequestStore.store[:subforem_domain])
    end
  rescue StandardError
    URL.url(uri, RequestStore.store[:subforem_domain])
  end

  def article_url(article, **options)
    base_url = URL.article(article)
    return base_url if options.blank?

    uri = Addressable::URI.parse(base_url)
    query_values = (uri.query_values || {}).merge(options.transform_keys(&:to_s).compact)
    uri.query_values = query_values.any? ? query_values : nil
    uri.to_s
  rescue StandardError
    base_url
  end

  def comment_url(comment)
    URL.comment(comment)
  end

  def reaction_url(reaction)
    URL.reaction(reaction)
  end

  def tag_url(tag, page = 1)
    URL.tag(tag, page)
  end

  def user_url(user)
    URL.user(user)
  end

  def organization_url(organization)
    URL.organization(organization)
  end

  # The pg_class estimate only moves when VACUUM/ANALYZE refreshes table stats,
  # so serve it from the in-process cache instead of querying on every auth render.
  def estimated_user_count
    @estimated_user_count ||= MemoryFirstCache.fetch("estimated_user_count", redis_expires_in: 10.minutes) do
      User.registered.estimated_count
    end
  end

  def display_estimated_user_count?
    estimated_user_count > LARGE_USERBASE_THRESHOLD
  end

  def admin_config_label(method, content = nil, model: Settings::General)
    content ||= tag.span(method.to_s.humanize)

    label_prefix = model.name.split("::").map(&:underscore).join("_")
    tag.label(content, class: "site-config__label crayons-field__label", for: "#{label_prefix}_#{method}")
  end

  def admin_config_description(content, **opts)
    tag.p(content, class: "crayons-field__description", **opts) unless content.empty?
  end

  def role_display_name(role)
    role.name.titlecase
  end

  def render_tag_link(tag, filled: false, monochrome: false, classes: "", path_suffix: nil)
    native_render_tag_link(tag, filled: filled, monochrome: monochrome, classes: classes, path_suffix: path_suffix) ||
      legacy_render_tag_link(tag, filled: filled, monochrome: monochrome, classes: classes, path_suffix: path_suffix)
  end

  def creator_settings_form?
    return unless User.with_role(:creator).any?

    creator = User.with_role(:creator).first
    !creator.checked_code_of_conduct && !creator.checked_terms_and_conditions
  end

  # This function is responsible for adding a policy class (and possibly the hidden class).  It's
  # applying some shortcuts to reduce the likelihood of any Cumulative Layout Shift.
  #
  # @param name [String,Symbol] the HTML element name (e.g. "li", "div", "a")
  # @param record [Object] the record for which we're testing a policy
  # @param query [Symbol, String] the query we're running on the policy
  # @param kwargs [Hash] The arguments pass, with modifications to the given :class (see
  #        implementation details).
  #
  # @yield the body of the HTML element
  #
  # @see ApplicationPolicy.dom_class_for
  # @see https://api.rubyonrails.org/classes/ActionView/Helpers/TagHelper.html#method-i-content_tag
  # @see ./app/javascript/packs/applyApplicationPolicyToggles.js
  def application_policy_content_tag(name, record:, query:, **kwargs, &block)
    dom_class = kwargs.delete(:class) || kwargs.delete("class") || ""
    dom_class += " #{ApplicationPolicy.dom_classes_for(record: record, query: query)}"

    content_tag(name, class: dom_class, **kwargs, &block)
  end

  def enabled_global_feature_flags
    RequestStore.store[:enabled_global_feature_flags] ||= MemoryFirstCache.fetch("enabled_global_feature_flags", redis_expires_in: 10.minutes) do
      FeatureFlag.all.select { |_, state| state == :on }.keys.join(" ")
    end
  end

  # Caches low-cardinality, self-invalidating layout fragments in L1 in-process memory
  # backed by L2 Rails.cache, reusing Rails' digest-versioned fragment cache key.
  def memory_first_fragment_cache(name, memory_expires_in: MemoryFirstCache::DEFAULT_MEMORY_EXPIRES_IN,
                                  redis_expires_in: nil, &block)
    return yield unless controller.perform_caching

    key = ActiveSupport::Cache.expand_cache_key(
      controller.combined_fragment_cache_key(cache_fragment_name(name)),
    )
    fragment = MemoryFirstCache.fetch(
      key, memory_expires_in: memory_expires_in, redis_expires_in: redis_expires_in, return_type: :string
    ) { capture(&block).to_s }
    safe_concat(fragment)
    nil
  end

  def header_link(path)
    if request.env["forem.custom_domain_org"].present?
      URL.url(path)
    else
      path
    end
  end

  def header_sign_up_link(path)
    if (custom_org = request.env["forem.custom_domain_org"]).present?
      main_app_path = OrgCustomDomainConstraint.main_app_path(
        custom_org,
        path: request.path,
        query: OrgCustomDomainConstraint.allowed_redirect_query(request.query_string),
        page_suffix: request.env["forem.custom_domain_page_suffix"],
      )
      return URL.url(path) if main_app_path.blank?

      uri = URI.parse(URL.url(path))
      query_params = Rack::Utils.parse_nested_query(uri.query)
      query_params["redirect_uri"] ||= main_app_path
      uri.query = query_params.to_query
      uri.to_s
    else
      subforem_aware_sign_up_url(path)
    end
  rescue URI::InvalidURIError, Rack::Utils::ParameterTypeError, Rack::Utils::InvalidParameterError
    URL.url(path)
  end

  # Rendered inside the shared 24h `footer-and-signup-modal` fragment cache
  # (keyed by host and subforem, not request.path). On custom domains, keep the
  # link relative so the cached fragment stays path-independent and clicks go
  # through ApplicationController#redirect_custom_domain_non_profile_pages with
  # the browser's same-origin Referer (which also stays fresh after InstantClick).
  def signup_modal_sign_up_link(path)
    return path if request.env["forem.custom_domain_org"].present?

    subforem_aware_sign_up_url(path)
  end

  def custom_domain_main_app_url(custom_org, page_suffix: nil)
    return unless custom_org.present?

    main_path = OrgCustomDomainConstraint.main_app_path(
      custom_org,
      path: request.path,
      query: request.query_string,
      page_suffix: page_suffix,
    )
    URL.url(main_path)
  end

  def main_stylesheets_fingerprint
    @main_stylesheets_fingerprint ||= begin
      combined = [
        stylesheet_path("minimal"),
        stylesheet_path("views"),
        stylesheet_path("crayons")
      ].join
      Digest::MD5.hexdigest(combined)[0..9]
    end
  end

  private

  def native_render_tag_link(tag, filled: false, monochrome: false, classes: "", path_suffix: nil)
    return unless defined?(ForemNative) && ForemNative.respond_to?(:render_tag_link)
    return if sub_uri_script_name_present?

    tag_name, tag_route = resolve_tag_name_and_route(tag)
    bg_hex = if tag.instance_of?(String) && (cached = preloaded_tag_colors[tag])
               cached[:background]
             else
               tag_colors(tag)[:background]
             end
    color = bg_hex.presence || Settings::UserExperience.primary_brand_color_hex
    ForemNative.render_tag_link(
      tag_name,
      tag_route,
      color,
      filled: filled,
      monochrome: monochrome,
      classes: classes,
      path_suffix: path_suffix.nil? ? "" : path_suffix,
    )&.html_safe # rubocop:disable Rails/OutputSafety
  end

  def resolve_tag_name_and_route(tag)
    return [tag, tag] if tag.instance_of?(String)

    tag_name = if tag.respond_to?(:accessible_name)
                 tag.accessible_name
               elsif tag.respond_to?(:name)
                 tag.name
               else
                 tag.to_s
               end
    tag_route = tag.respond_to?(:name) ? tag.name : tag.to_s
    [tag_name, tag_route]
  end

  def sub_uri_script_name_present?
    return true if respond_to?(:request) && request && !request.script_name.empty?
    if respond_to?(:controller) && controller
      return controller.default_url_options[:script_name].present?
    end

    respond_to?(:url_options) && url_options[:script_name].present?
  end

  def legacy_render_tag_link(tag, filled: false, monochrome: false, classes: "", path_suffix: nil)
    tag_name =
      if tag.respond_to?(:accessible_name)
        tag.accessible_name
      elsif tag.respond_to?(:name)
        tag.name
      else
        tag.to_s
      end
    tag_route =
      if tag.respond_to?(:name)
        tag.name
      else
        tag.to_s
      end
    color = tag_colors(tag)[:background].presence || Settings::UserExperience.primary_brand_color_hex
    color_faded = Color::CompareHex.new([color]).opacity(0.1)
    label = safe_join([content_tag(:span, "#", class: "crayons-tag__prefix"), tag_name])

    options = {
      class: "crayons-tag #{'crayons-tag--filled' if filled} #{'crayons-tag--monochrome' if monochrome} #{classes}",
      style: "
        --tag-bg: #{color_faded};
        --tag-prefix: #{color};
        --tag-bg-hover: #{color_faded};
        --tag-prefix-hover: #{color};
      "
    }

    link_to(label, tag_path(tag_route) + path_suffix.to_s, options)
  end

  # ForemNative mirrors ActiveSupport's default JSONGemEncoder, so only use it while that encoder
  # is in place. It returns nil for Floats, Times, SafeBuffers, and other values needing as_json.
  def native_structured_data_json(data)
    encoding = ActiveSupport::JSON::Encoding
    return unless encoding.json_encoder == encoding::JSONGemEncoder

    ForemNative.encode_json(data, escape_html_entities: encoding.escape_html_entities_in_json)
  end

  def legacy_structured_data_json(data)
    data.to_json
  end

  def legacy_beautified_url(url)
    url.sub(%r{\A((https?|ftp):/)?/}, "").sub(/\?.*/, "").chomp("/")
  rescue StandardError
    url
  end

  # Handles the URLs ForemNative declines (non-ASCII hosts, other schemes, dot segments, ...).
  def legacy_normalize_url(url)
    Addressable::URI.parse(url).normalize.to_s
  end

  def preloaded_tag_colors
    @preloaded_tag_colors ||= {}
  end

  def tag_colors_cache_key(tag_name)
    "view-helper-#{tag_name}/tag_colors"
  end

  def find_tag_colors(tag_name)
    if (found_tag = Tag.select(%i[bg_color_hex text_color_hex]).find_by(name: tag_name))
      { background: found_tag.bg_color_hex, color: found_tag.text_color_hex }
    else
      DEFAULT_TAG_COLORS.dup
    end
  end

  def find_tag_colors_by_name(tag_names)
    found = Tag.where(name: tag_names).pluck(:name, :bg_color_hex, :text_color_hex)
      .to_h { |name, bg, text| [name, { background: bg, color: text }] }
    tag_names.index_with { |name| found[name] || DEFAULT_TAG_COLORS.dup }
  end

  def expand_shorthand_hex(color)
    return color if color.blank?

    stripped = color.to_s.strip
    return stripped.gsub(/[[:xdigit:]]/) { |digit| digit * 2 } if stripped.match?(/\A#[[:xdigit:]]{3}\z/)
    return stripped if stripped.match?(/\A#[[:xdigit:]]{6}\z/)

    color
  end

  def org_brand_css_vars(hex)
    "--accent-brand: #{hex.brightness(1)}; " \
      "--accent-brand-darker: #{hex.brightness(0.8)}; " \
      "--accent-brand-lighter: #{hex.brightness(1.35)}; " \
      "--accent-brand-rgb: #{hex.brightness(1, only_values: true)}; " \
      "--accent-brand-darker-rgb: #{hex.brightness(0.8, only_values: true)}; " \
      "--accent-brand-lighter-rgb: #{hex.brightness(1.35, only_values: true)}; " \
      "--button-primary-bg: #{hex.brightness(1)}; " \
      "--button-primary-bg-hover: #{hex.brightness(0.8)}; " \
      "--link-branded-color: #{hex.brightness(1)}; " \
      "--link-branded-color-hover: #{hex.brightness(0.8)};"
  end

  def org_dark_brand_css_vars(hex)
    lighter_amount = hex.brightness(1.35).length == 7 ? 1.35 : 1
    "--org-dark-accent-brand: #{hex.brightness(1)}; " \
      "--org-dark-accent-brand-darker: #{hex.brightness(0.8)}; " \
      "--org-dark-accent-brand-lighter: #{hex.brightness(lighter_amount)}; " \
      "--org-dark-accent-brand-rgb: #{hex.brightness(1, only_values: true)}; " \
      "--org-dark-accent-brand-darker-rgb: #{hex.brightness(0.8, only_values: true)}; " \
      "--org-dark-accent-brand-lighter-rgb: #{hex.brightness(lighter_amount, only_values: true)}; " \
      "--org-dark-link-branded-color: #{hex.brightness(1)}; " \
      "--org-dark-link-branded-color-hover: #{hex.brightness(0.8)};"
  end
end
