class ApplicationController < ActionController::Base
  class RedirectRequired < StandardError
    attr_reader :url, :status, :allow_other_host
    def initialize(url, status: :moved_permanently, allow_other_host: true)
      @url = url
      @status = status
      @allow_other_host = allow_other_host
      super("Redirect to #{url} required")
    end
  end

  rescue_from RedirectRequired do |exception|
    redirect_to exception.url, allow_other_host: exception.allow_other_host, status: exception.status
  end

  before_action :redirect_www_and_unregistred_subforems_to_root
  before_action :redirect_all_subforems_to_default
  before_action :configure_permitted_parameters, if: :devise_controller?
  skip_before_action :track_ahoy_visit
  before_action :set_session_domain
  after_action :set_unauthenticated_session_expiry
  before_action :verify_private_forem
  protect_from_forgery with: :exception, prepend: true
  before_action :set_devise_rememberable_options # Add this line
  before_action :remember_cookie_sync
  before_action :forward_to_app_config_domain
  before_action :redirect_custom_domain_non_profile_pages
  before_action :determine_locale
  before_action :set_request_signed_in_context
  after_action  :clear_request_store

  include SessionCurrentUser
  include ValidRequest
  include Pundit::Authorization
  include CachingHeaders
  include AgentPageRenderable
  include ImageUploads
  include DevelopmentDependencyChecks if Rails.env.development?
  include Devise::Controllers::Rememberable

  # We are not currently using this, as we're going to prefer manual review in prod.
  # This was removed due to flakiness.
  # include EdgeCacheSafetyCheck unless Rails.env.production?

  rescue_from ActionView::MissingTemplate, with: :respond_with_missing_template

  rescue_from ActionController::UnknownFormat, with: :respond_with_not_acceptable

  rescue_from RateLimitChecker::LimitReached do |exc|
    error_too_many_requests(exc)
  end

  rescue_from ActionController::InvalidAuthenticityToken do
    ForemStatsClient.increment(
      "users.invalid_authenticity_token",
      tags: ["controller_name:#{controller_name}", "path:#{request.fullpath}"],
    )
    respond_to do |format|
      format.html { render plain: I18n.t("application_controller.invalid_authenticity_token"), status: :unprocessable_entity }
      format.json { render json: { error: I18n.t("application_controller.invalid_authenticity_token") }, status: :unprocessable_entity }
    end
  end

  rescue_from ApplicationPolicy::UserSuspendedError, with: :respond_with_user_suspended

  rescue_from Pundit::NotAuthorizedError, with: :user_not_authorized

  around_action :handle_argument_error

  PUBLIC_CONTROLLERS = %w[async_info
                          confirmations
                          deep_links
                          ga_events
                          health_checks
                          instances
                          invitations
                          omniauth_callbacks
                          passwords
                          registrations
                          service_worker].freeze
  private_constant :PUBLIC_CONTROLLERS

  CONTENT_CHANGE_PATHS = [
    "/onboarding/tags", # Needs to change when suggested_tags is edited.
    "/onboarding", # Page is cached at edge.
    "/", # Page is cached at edge.
  ].freeze
  private_constant :CONTENT_CHANGE_PATHS

  CONTENT_CHANGE_SURROGATE_KEYS = %w[
    tags
    onboarding-slideshow
    main_app_home_page
  ].freeze
  private_constant :CONTENT_CHANGE_SURROGATE_KEYS

  # @!scope class
  # @!attribute [w] api_action
  #   If set to true, all actions on the class (and subclasses) will be considered "api_actions"
  #
  #   @param input [Boolean]
  #   @see ApplicationController#api_action?
  #   @see ApplicationController#verify_private_forem
  #   @see https://api.rubyonrails.org/classes/Class.html#method-i-class_attribute Class.class_attribute
  class_attribute :api_action, default: false, instance_writer: false

  # @!scope instance
  # @!attribute [r] api_action?
  #   By default, all actions are *not* an `api_action?`
  #   @return [TrueClass] if the current requested action is for the API
  #   @return [FalseClass] if the current requested action is not part of the API
  #   @see Api::V0::ApiController
  #   @see Api::V1::ApiController
  #   @see ApplicationController.api_action
  #   @see ApplicationController#verify_private_forem

  def verify_private_forem
    return if controller_name.in?(PUBLIC_CONTROLLERS)
    return if self.class.module_parent.to_s == "Admin"
    return if Settings::UserExperience.public || user_signed_in?

    if api_action?
      authenticate!
    elsif (@page = Page.landing_page)
      render template: "pages/show"
    else
      @user ||= User.new
      render template: "devise/registrations/new"
    end
  end

  # When called, raise ActiveRecord::RecordNotFound.
  #
  # @raise [ActiveRecord::RecordNotFound] when called
  def not_found
    if (org = request.env["forem.custom_domain_org"]).present?
      # These redirects inherit the action's edge-cache headers. Tag them with the org key, which
      # EdgeCache::BustArticle purges whenever an org article changes, so a redirect cached while a
      # post was a draft (or before it existed) doesn't outlive its publication.
      set_surrogate_key_header(org.record_key)

      redirect_rule = RequestRedirect.find_by(
        request_domain: request.host&.downcase,
        original_url: request.fullpath
      )
      
      redirect_rule ||= RequestRedirect.find_by(
        request_domain: request.host&.downcase,
        original_url: request.path
      )
      
      if redirect_rule
        raise RedirectRequired.new(redirect_rule.destination_url, status: :moved_permanently)
      end

      main_app_domain = Settings::General.app_domain
      if main_app_domain.present? && request.host&.downcase != main_app_domain.downcase
        raise RedirectRequired.new("#{request.protocol}#{main_app_domain}#{request.fullpath}", status: :moved_permanently)
      end
    end

    raise ActiveRecord::RecordNotFound, "Not Found"
  end

  # When called, raise ActionController::RoutingError.
  # @raise [ActionController::RoutingError] when called
  def routing_error
    raise ActionController::RoutingError, "Routing Error"
  end

  # A missing template usually means the format negotiated from the Accept header has no
  # template (e.g. a feed reader or bot asking for JSON on an HTML-only page), not that the
  # page is missing. Render the 404 here rather than raising, so the response keeps headers that
  # stop Fastly from caching it: an edge-cached 404 without Vary: Accept is served to browsers
  # requesting the same URL, and carries no surrogate key for a purge to clear it.
  def respond_with_missing_template
    add_vary_header("Accept")
    render_private_not_found
  end

  # The answer depends on the Accept header, so it must never be edge cached under the page URL,
  # where it would be served to browsers asking for HTML.
  def respond_with_not_acceptable(exception)
    raise exception if api_action?

    unset_cache_control_headers
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["Surrogate-Control"] = "no-store"
    add_vary_header("Accept")
    head :not_acceptable
  end

  # Renders a 404 directly with `Cache-Control: private, no-store` instead of raising
  # ActiveRecord::RecordNotFound so Fastly never caches a per-viewer denial across users.
  def render_private_not_found
    unset_cache_control_headers
    response.headers["Cache-Control"] = "private, no-store"

    if request.format.html?
      render file: Rails.public_path.join("404.html"), layout: false, status: :not_found, content_type: "text/html"
    else
      head :not_found
    end
  end

  # When called render unauthorized JSON status and raise Pundit::NotAuthorizedError
  #
  # @raise [Pundit::NotAuthorizedError]
  #
  # @note [@jeremyf] It's a little surprising that we both render a JSON response and raise an
  #       exception.
  def not_authorized
    render json: { error: I18n.t("application_controller.not_authorized") }, status: :unauthorized
    raise Pundit::NotAuthorizedError, "Unauthorized"
  end

  def user_not_authorized
    raise Pundit::NotAuthorizedError, "You are not authorized to perform this action."
  end

  def bad_request
    respond_to do |format|
      format.html do
        raise if Rails.env.development?

        render plain: "The request could not be understood (400).", status: :bad_request
      end
      format.json do
        render json: { error: I18n.t("application_controller.bad_request") }, status: :bad_request
      end
      format.any do
        render plain: "The request could not be understood (400).", status: :bad_request
      end
    end
  end

  def handle_argument_error
    yield
  rescue ArgumentError => exception
    if exception.message.include?("string contains null byte") || exception.message.include?("invalid byte sequence")
      bad_request
    else
      raise exception
    end
  end

  def error_too_many_requests(exc)
    response.headers["Retry-After"] = exc.retry_after
    render json: { error: exc.message, status: 429 }, status: :too_many_requests
  end

  # This method is envisioned as a :before_action callback.
  #
  # @return [TrueClass] if we have a current_user
  # @return [FalseClass] if we don't have a current_user
  #
  # @see {#authenticate_user!} for when you want to raise an error if we don't have a current user.
  def authenticate_user
    return false unless current_user

    Honeycomb.add_field("current_user_id", current_user.id)
    true
  end

  # @deprecated Use {#authenticate_user} and #{ApplicationPolicy}.
  #
  # When we don't have a current user, render a response that prompts the requester to authenticate.
  # This function circumvents the work that should be done in the {ApplicationPolicy} layer.
  #
  # @return [TrueClass] if we have an authenticated user
  #
  # @note This method is envisioned as a :before_action callback.
  #
  # @see {#authenticate_user}
  # @see {ApplicationPolicy} for discussion around authentication and authorization.
  def authenticate_user!(_opts = {})
    return true if authenticate_user

    respond_with_request_for_authentication
  end

  def set_subforem_cors_headers
    allowed_origins = Subforem.cached_domains.map { |domain| "https://#{domain}" }

    if allowed_origins.include?(request.origin)
      response.set_header("Access-Control-Allow-Origin", request.origin)
    end

    response.set_header("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS, HEAD")
    response.set_header("Access-Control-Allow-Headers", "Origin, Content-Type, Accept, Authorization, X-Requested-With")
    response.set_header("Access-Control-Allow-Credentials", "true") # If credentials (cookies) are needed
  end

  def should_redirect_to_subforem?(article)
    return false if Subforem.disabled_by_env?

    subforem_not_same = article.subforem_id.present? && article.subforem_id != RequestStore.store[:subforem_id]
    subforem_not_default_and_no_subforem_id = article.subforem_id.blank? &&
      RequestStore.store[:subforem_id].present? &&
      (RequestStore.store[:subforem_id] != RequestStore.store[:default_subforem_id])
    subforem_not_same || subforem_not_default_and_no_subforem_id
  end

  def redirect_page_if_different_subforem
    return if Subforem.disabled_by_env?
    return unless @page.subforem_id.present? &&
      RequestStore.store[:subforem_id].present? &&
      @page.subforem_id != RequestStore.store[:subforem_id]

    target_url = embedded_view? ? "#{URL.page(@page)}?mode=embed" : URL.page(@page)
    redirect_to target_url, allow_other_host: true, status: :moved_permanently
  end

  def respond_with_request_for_authentication
    respond_to do |format|
      format.html { redirect_to new_magic_link_path }
      format.json { render json: { error: I18n.t("application_controller.please_sign_in") }, status: :unauthorized }
    end
  end

  def redirect_permanently_to(url = nil, **args)
    if url
      redirect_to(url + internal_nav_param, status: :moved_permanently)
    else
      redirect_to(args.merge({ i: params[:i] }), status: :moved_permanently)
    end
  end

  def customize_params
    params[:signed_in] = user_signed_in?.to_s
  end

  # This method is used by Devise to decide which is the path to redirect
  # the user to after a successful log in
  def after_sign_in_path_for(resource)
    if current_user.saw_onboarding
      path = request.env["omniauth.origin"] || stored_location_for(resource) || root_path(signin: "true")

      parsed_path = URI.parse(path).path
      if parsed_path == "/signout_confirm" || parsed_path&.start_with?("/users/password")
        path = root_path(signin: "true")
      end

      signin_param = { "signin" => "true" } # the "signin" param is used by the service worker

      uri = Addressable::URI.parse(path)
      uri.scheme = nil
      uri.host = nil
      uri.port = nil
      uri.path = "/" if uri.path.blank?
      uri.path = "/#{uri.path}" unless uri.path.start_with?("/")
      uri.query_values = if uri.query_values
                           # Ignore i=i (internal navigation) param
                           uri.query_values.except("i").merge(signin_param)
                         else
                           signin_param
                         end

      uri.to_s
    else
      referrer = request.env["omniauth.origin"] || "none"
      onboarding_path(referrer: referrer)
    end
  end

  def after_accept_path_for(_resource)
    onboarding_path
  end

  # @deprecated This is a policy related question and should be part of an ApplicationPolicy
  def check_suspended
    return unless current_user&.spam_or_suspended?

    respond_with_user_suspended
  end

  def respond_with_user_suspended
    unset_cache_control_headers
    set_no_cache_header
    response.status = :forbidden
    render "pages/forbidden"
  end

  def internal_navigation?
    params[:i] == "i" || params[:i].to_s.match?(/\A[a-f0-9]{8,12}\z/)
  end
  helper_method :internal_navigation?

  def embedded_view?
    params[:mode] == "embed"
  end
  helper_method :embedded_view?

  def feed_style_preference
    Settings::UserExperience.feed_style
  end
  helper_method :feed_style_preference

  def set_no_cache_header
    response.headers["Cache-Control"] = "no-cache, no-store"
    response.headers["Pragma"] = "no-cache"
    response.headers["Expires"] = "Fri, 01 Jan 1990 00:00:00 GMT"
  end

  def rate_limit!(action)
    rate_limiter.check_limit!(action)
  end

  def rate_limiter
    (current_user || anonymous_user).rate_limiter
  end

  def anonymous_user
    User.new(ip_address: request.env["HTTP_FASTLY_CLIENT_IP"] || request.remote_ip)
  end

  def initialize_stripe
    Stripe.api_key = Settings::General.stripe_api_key

    return unless Rails.env.development? && Stripe.api_key.present?

    Stripe.log_level = Stripe::LEVEL_INFO
  end

  def determine_locale
    I18n.locale = if Constants::Settings::UserExperience::SUPPORTED_LOCALES.key?(params[:locale])
                    params[:locale]
                  else
                    Settings::UserExperience.default_locale
                  end
  end

  def set_devise_rememberable_options
    # Determine the domain based on the request
    domain = if Rails.env.production?
               # List of your secondary domains
               secondary_domains = ApplicationConfig["SECONDARY_APP_DOMAINS"].to_s.split(",").map(&:strip)
               if secondary_domains.include?(request.host)
                 request.session_options[:domain] = root_domain(request.host)
               else
                 Settings::General.app_domain.present? ? root_domain(Settings::General.app_domain) : ApplicationConfig["APP_DOMAIN"]
               end
             else
               # In non-production environments, don't set the domain
               nil
             end

    # Set the rememberable options for Devise
    request.env["devise.rememberable_options"] = {
      domain: domain,
      secure: ApplicationConfig["FORCE_SSL_IN_RAILS"] == "true",
      httponly: true
    }
  end

  def remember_cookie_sync
    # Set remember cookie token in case not properly set.
    if cookies[:remember_user_token].blank? &&
        user_signed_in?
      current_user.remember_me = true
      current_user.remember_me!
      remember_me(current_user)
    end
  end

  def set_request_signed_in_context
    RequestStore.store[:user_signed_in] = user_signed_in?
    RequestStore.store[:custom_domain_org] = request.env["forem.custom_domain_org"]
  end

  def after_sign_out_path_for(_resource_or_scope)
    "/enter"
  end

  def current_user_by_token
    token = Authentication::AuthToken.extract_bearer_token(request.headers["Authorization"])
    return unless token

    payload = decode_auth_token(token)
    return unless payload && payload["user_id"]
    return if payload["purpose"] == Authentication::AuthToken::AUTH_PASS_PURPOSE

    user = User.find_by(id: payload["user_id"])
    return unless user && Authentication::AuthToken.valid_for_user?(payload, user)

    @current_user = user
    @token_authenticated = true
  end

  def token_authenticated?
    @token_authenticated
  end

  def decode_auth_token(token)
    native = ForemNative.verify_hs256_jwt(token, Rails.application.secret_key_base, Time.now.to_i)
    return if native == false
    return native if native

    legacy_decode_auth_token(token)
  end

  def client_geolocation
    if session_current_user_id
      request.headers["X-Client-Geo"]
    else
      request.headers["X-Cacheable-Client-Geo"]
    end
  end
  helper_method :client_geolocation

  def default_email_optin_allowed?
    return false if Settings::General.geos_with_allowed_default_email_opt_in.blank?

    Settings::General.geos_with_allowed_default_email_opt_in.any? do |geo|
      client_geolocation.to_s.starts_with?(geo)
    end
  end
  helper_method :default_email_optin_allowed?

  def forward_to_app_config_domain
    # Do not redirect if we are intentionally passing a domain for context.
    return if params[:passed_domain].present?

    # Let's only redirect get requests for this purpose.
    return unless request.get? &&
      # If the request equals the original set domain, e.g. forem-x.forem.cloud.
      request.host == ENV["APP_DOMAIN"] &&
      # If the app domain config has now been set, let's go there instead.
      ENV["APP_DOMAIN"] != Settings::General.app_domain

    redirect_to URL.url(request.fullpath), allow_other_host: true
  end

  def bust_content_change_caches
    EdgeCache::PurgeByKey.call(CONTENT_CHANGE_SURROGATE_KEYS, fallback_paths: CONTENT_CHANGE_PATHS)
    Settings::General.admin_action_taken_at = Time.current # Used as cache key
  end

  def feature_flag_enabled?(flag_name, acting_as: current_user)
    FeatureFlag.enabled_for_user?(flag_name, acting_as)
  end

  helper_method :feature_flag_enabled?

  private

  # Page number from the query string. Array and hash values (`page[]=1`) are not
  # numbers, so they fall back to the first page instead of raising on `to_i`.
  def page_number_param
    params[:page].is_a?(String) ? params[:page].to_i : 1
  end

  def redirect_custom_domain_non_profile_pages
    org = custom_domain_org
    return unless org.present?
    return unless request.get? || request.head?
    return unless request.format.html? || markdown_rendition_request?

    if controller_name == "stories" && (action_name.in?(%w[custom_domain_index custom_domain_show]) || (action_name == "index" && params[:page_suffix].present?))
      return
    end

    if (controller_name == "pages" && action_name == "robots") || controller_name == "sitemaps"
      return
    end

    main_app_domain = Settings::General.app_domain
    if main_app_domain.present? && request.host&.downcase != main_app_domain.downcase
      if request.path == "/enter"
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Surrogate-Control"] = "no-store"

        enter_redirect_url = custom_domain_enter_redirect_url(org, main_app_domain) ||
          "#{request.protocol}#{main_app_domain}#{request.fullpath}"
        return redirect_to enter_redirect_url, allow_other_host: true, status: :found
      end

      redirect_to "#{request.protocol}#{main_app_domain}#{request.fullpath}", allow_other_host: true, status: :moved_permanently
    end
  end

  def custom_domain_enter_redirect_url(org, main_app_domain)
    return if params[:redirect_uri].present? || request.referer.blank?

    referer_uri = URI.parse(request.referer)
    return unless referer_uri.host&.downcase == request.host&.downcase

    referer_path = referer_uri.path.presence || "/"
    first_segment = referer_path.split("/")[1]
    return if OrgCustomDomainConstraint.platform_path?(first_segment, referer_path)

    redirect_uri = OrgCustomDomainConstraint.main_app_path(
      org,
      path: referer_path,
      query: OrgCustomDomainConstraint.allowed_redirect_query(referer_uri.query),
      page_suffix: custom_domain_clean_page_suffix(org, referer_path),
    )
    return if redirect_uri.blank?

    target_uri = URI.parse("#{request.protocol}#{main_app_domain}#{request.fullpath}")
    query_params = Rack::Utils.parse_nested_query(target_uri.query)
    query_params["redirect_uri"] = redirect_uri
    target_uri.query = query_params.to_query
    target_uri.to_s
  rescue URI::InvalidURIError, Rack::Utils::ParameterTypeError, Rack::Utils::InvalidParameterError
    nil
  end

  def custom_domain_clean_page_suffix(org, referer_path)
    segments = referer_path.split("/").compact_blank
    return unless segments.length == 1
    return unless FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[org])

    slug = segments.first
    return if org.articles.exists?(slug: slug)
    return slug if org.pages.non_embed_html.exists?(slug: "#{org.slug}/#{slug}")

    nil
  end

  def custom_domain_org
    request.env["forem.custom_domain_org"] ||= OrgCustomDomainConstraint.custom_domain_org_for_host(request.host)
  end

  def redirect_www_and_unregistred_subforems_to_root
    # This redirect should ideally be done at the edge, but if that is not possible, we can do it here.
    return unless ApplicationConfig["REDIRECT_WWW_TO_ROOT"] == "true"

    host = request.host&.downcase
    if host.start_with?("www.")
      new_host = host.sub(/^www\./i, "")
      redirect_to("#{request.protocol}#{new_host}#{request.fullpath}", allow_other_host: true,
                                                                       status: :moved_permanently)
    elsif RequestStore.store[:root_subforem_domain].present? &&
        host.end_with?(".#{RequestStore.store[:root_subforem_domain]}") &&
        RequestStore.store[:subforem_id].blank?
      # Check memory-first cache to avoid redirecting custom organization domains
      cache_key = "org_custom_domain_id:#{host}"
      org_id = MemoryFirstCache.fetch(cache_key) do
        org = Organization.find_by(custom_domain: host)
        org ? org.id : "not_found"
      end

      is_custom_org_domain = org_id.present? && org_id != "not_found"
      return if is_custom_org_domain

      new_host = RequestStore.store[:root_subforem_domain]
      redirect_to("#{request.protocol}#{new_host}#{request.fullpath}", allow_other_host: true,
                                                                       status: :moved_permanently)
    end
  end

  def redirect_all_subforems_to_default
    return unless ENV["REDIRECT_ALL_SUBFOREMS_TO_DEFAULT"] == "true"
    return if RequestStore.store[:default_subforem_domain].blank?

    host = request.host&.downcase

    # Do not redirect the default subforem domain itself
    return if host == RequestStore.store[:default_subforem_domain]&.downcase

    # Check memory-first cache
    cache_key = "org_custom_domain_id:#{host}"
    org_id = MemoryFirstCache.fetch(cache_key) do
      org = Organization.find_by(custom_domain: host)
      org ? org.id : "not_found"
    end

    is_custom_org_domain = org_id.present? && org_id != "not_found"
    return if is_custom_org_domain

    is_subforem_subdomain = RequestStore.store[:root_subforem_domain].present? &&
      host.end_with?(".#{RequestStore.store[:root_subforem_domain]}")
    is_registered_subforem = RequestStore.store[:subforem_id].present? &&
      RequestStore.store[:subforem_id] != RequestStore.store[:default_subforem_id]

    return unless is_subforem_subdomain || is_registered_subforem

    new_host = RequestStore.store[:default_subforem_domain]
    redirect_to("#{request.protocol}#{new_host}#{request.fullpath}", allow_other_host: true,
                                                                     status: :moved_permanently)
  end

  def configure_permitted_parameters
    devise_parameter_sanitizer.permit(:sign_up, keys: %i[username name profile_image profile_image_url])
    devise_parameter_sanitizer.permit(:accept_invitation, keys: %i[name])
  end

  def set_unauthenticated_session_expiry
    # If the user is unauthenticated, expire their session quickly to save Redis memory.
    # Authenticated users use the default `expire_after` defined in config/initializers/session_store.rb
    return if request.session_options[:skip]
    return if user_signed_in?

    configured_ttl = ApplicationConfig["ANONYMOUS_SESSION_EXPIRY_SECONDS"]
    ttl_seconds = if configured_ttl.present?
                    configured_ttl.to_i
                  else
                    2.days.to_i
                  end

    request.session_options[:expire_after] = ttl_seconds
  end

  def legacy_decode_auth_token(token)
    JWT.decode(token, Rails.application.secret_key_base, true, algorithm: "HS256")[0]
  rescue JWT::ExpiredSignature
    nil
  rescue StandardError
    nil
  end

  def set_session_domain
    if Rails.env.production?
      # List of your secondary domains
      secondary_domains = ApplicationConfig["SECONDARY_APP_DOMAINS"].to_s.split(",").map(&:strip)
      if secondary_domains.include?(request.host)
        request.session_options[:domain] = root_domain(request.host)
      else
        # For main domain, set to ApplicationConfig["APP_DOMAIN"]
        request.session_options[:domain] =
          Settings::General.app_domain.present? ? root_domain(Settings::General.app_domain) : ApplicationConfig["APP_DOMAIN"]
      end
    else
      # In non-production environments, don't set the domain
      request.session_options[:domain] = nil
    end
  end

  def root_domain(host)
    domain = ForemNative.public_suffix_domain(host)
    return domain if domain
    return host if domain == false

    # The `default_rule: nil` option ensures it raises an error if the domain is invalid
    parsed = PublicSuffix.parse(host, default_rule: nil)
    parsed.domain # Returns the domain with TLD, e.g. "example.com"
  rescue PublicSuffix::DomainInvalid
    host
  end

  def internal_nav_param
    return "" unless internal_navigation?

    "?i=#{params[:i]}"
  end

  def clear_request_store
    # Clear RequestStore in development/test to avoid lingering. Not important in prod.
    RequestStore.clear! unless Rails.env.production?
  end
end
