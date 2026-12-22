require Rails.root.join("lib/local_redis/rack_attack_proxy")
if Rails.cache.is_a?(ActiveSupport::Cache::LocalRedisCacheStore)
  Rack::Attack.cache.store = Rails.cache
end

Rack::Attack.throttled_response_retry_after_header = true

module Rack
  class Attack
    ADMIN_API_CACHE_KEY = "rack_attack_admin_api_keys".freeze
    SINGLE_RESOURCE_ADMIN_API_CACHE_KEY = "rack_attack_single_resource_admin_api_keys_v2".freeze
    ADMIN_ROLES = %w[admin super_admin tech_admin].freeze
    SINGLE_RESOURCE_ADMIN_WRITE_LIMIT = 10
    SINGLE_RESOURCE_ADMIN_WRITE_PER_MINUTE_LIMIT = 300
    SINGLE_RESOURCE_ADMIN_READ_LIMIT = 20
    SINGLE_RESOURCE_ADMIN_READ_PER_MINUTE_LIMIT = 240
    SINGLE_RESOURCE_ADMIN_SEARCH_PER_MINUTE_LIMIT = 120
    API_PATH_REGEX = %r{\A(?:/locale/[^/]+)?/api/}
    API_SEARCH_PATH_REGEX = %r{
      \A(?:/locale/[^/]+)?/api/(?:v\d+/)?
      (?:(?:articles|users|concepts)/(?:semantic_)?search|related_articles)(?:\.json)?\z
    }x
    API_USERS_PATH_REGEX = %r{\A(?:/locale/[^/]+)?/api/(?:v\d+/)?users(?:/|\.[^/.?]+|\z)}
    SEARCH_PATH_REGEX = %r{\A(?:/locale/[^/]+)?/search(?:/|\.[^/.?]+|\z)}
    SEARCH_PAGE_PATH_REGEX = %r{\A(?:/locale/[^/]+)?/search(?:\.[^/.?]+)?\z}
    NEW_ARTICLE_PATH_REGEX = %r{\A(?:/locale/[^/]+)?/new(?:/[^/]+)?(?:\.[^/.?]+)?\z}
    MAGIC_LINK_CREATE_PATH_REGEX = %r{\A(?:/locale/[^/]+)?/magic_links(?:\.[^/.?]+)?\z}
    MAGIC_LINK_SHOW_PATH_REGEX = %r{\A(?:/locale/[^/]+)?/magic_links/(?!new(?:\.[^/.?]+)?\z)[^/]+\z}
    ORG_DIRECTORY_PREVIEW_PATH_REGEX = %r{\A(?:/locale/[^/]+)?/orgs/[^/]+/preview(?:\.[^/.?]+)?\z}

    # Method that checks API Key from the request and returns true if it
    # belongs to an admin, false otherwise
    def self.admin_api_key?(request)
      api_key = request.env["HTTP_API_KEY"]
      return false if api_key.nil?

      # Admin API Secrets are cached to avoid making DB queries on each request
      admin_keys = Rails.cache.fetch(ADMIN_API_CACHE_KEY, expires_in: 24.hours) do
        ApiSecret.joins(user: :roles)
          .where(roles: { name: ADMIN_ROLES })
          .group("api_secrets.id")
          .pluck(:secret)
      end

      admin_keys.include?(api_key)
    end

    # Returns the user_id when the request's API key belongs to an active (non-suspended,
    # non-spam) user with an active single_resource_admin grant (unrestricted or restricted
    # with at least one valid allow clause).
    def self.single_resource_admin_user_id(request)
      api_key = request.env["HTTP_API_KEY"]
      return unless api_key.is_a?(String) && !api_key.empty?

      keys = Rails.cache.fetch(SINGLE_RESOURCE_ADMIN_API_CACHE_KEY, expires_in: 24.hours) do
        fetch_single_resource_admin_api_keys
      end

      keys[api_key]
    end

    def self.single_resource_admin_api_key?(request)
      single_resource_admin_user_id(request).present?
    end

    def self.elevated_api_key?(request)
      admin_api_key?(request) || single_resource_admin_api_key?(request)
    end

    def self.clear_single_resource_admin_api_cache!
      ActiveRecord.after_all_transactions_commit do
        Rails.cache.delete(SINGLE_RESOURCE_ADMIN_API_CACHE_KEY)
      end
    end

    def self.fetch_single_resource_admin_api_keys
      rows = ApiSecret
        .joins("INNER JOIN users_roles ON users_roles.user_id = api_secrets.user_id")
        .joins("INNER JOIN roles ON roles.id = users_roles.role_id")
        .where(roles: { name: SubPermissions::ROLE_NAME })
        .pluck(:secret, :user_id, "roles.resource_type",
               Arel.sql("users_roles.sub_permissions IS NULL"),
               "users_roles.sub_permissions")
      return {} if rows.empty?

      candidate_user_ids = rows.map(&:second).uniq
      blocked_user_ids = UserRole.joins(:role)
        .where(user_id: candidate_user_ids, roles: { name: %w[suspended spam] })
        .distinct
        .pluck(:user_id)
        .to_set

      rows.each_with_object({}) do |(secret, user_id, resource_type, unrestricted, raw_sub_permissions), secrets|
        next if blocked_user_ids.include?(user_id)
        next unless active_single_resource_admin_grant?(resource_type, unrestricted, raw_sub_permissions)

        secrets[secret] = user_id
      end
    end
    private_class_method :fetch_single_resource_admin_api_keys

    def self.active_single_resource_admin_grant?(resource_type, unrestricted, raw_sub_permissions)
      return true if unrestricted

      SubPermissions::Config.new(raw_sub_permissions, resource_type: resource_type).allows_any?
    end
    private_class_method :active_single_resource_admin_grant?

    # Checks whether the request carries a server-verified session (Redis session / Warden)
    # or a verified admin API key, without trusting raw unverified cookie/header values.
    def self.verified_signed_in?(request)
      session = request.env["rack.session"]
      return true if session && session["warden.user.user.key"].present?

      warden = request.env["warden"]
      return true if warden.respond_to?(:authenticated?) && warden.authenticated?(:user)

      admin_api_key?(request)
    end

    # Checks whether the request is from a signed-in user (via session/Warden, remember cookie, or API key)
    def self.user_signed_in?(request)
      session = request.env["rack.session"]
      return true if session && session["warden.user.user.key"].present?

      warden = request.env["warden"]
      return true if warden.respond_to?(:authenticated?) && warden.authenticated?(:user)

      return true if request.cookies["remember_user_token"].present?
      return true if request.env["HTTP_API_KEY"].present?

      false
    end

    class Request < ::Rack::Request
      def track_and_return_ip
        fastly_ip = env["HTTP_FASTLY_CLIENT_IP"]
        if ApplicationConfig["FASTLY_API_KEY"].present? && fastly_ip.present?
          fastly_ip
        else
          ActionDispatch::Request.new(env).remote_ip
        end
      end

      def api_path?
        normalized_path.match?(API_PATH_REGEX)
      end

      def api_write?
        (put? || patch? || post? || delete?) && api_path?
      end

      def api_users_read?
        (get? || head?) && normalized_path.match?(API_USERS_PATH_REGEX)
      end

      def search_endpoint?
        normalized_path.match?(SEARCH_PATH_REGEX)
      end

      def search_page?
        normalized_path.match?(SEARCH_PAGE_PATH_REGEX)
      end

      def new_article_page?
        (get? || head?) && normalized_path.match?(NEW_ARTICLE_PATH_REGEX)
      end

      def magic_link_create?
        post? && normalized_path.match?(MAGIC_LINK_CREATE_PATH_REGEX)
      end

      def magic_link_show?
        normalized_path.match?(MAGIC_LINK_SHOW_PATH_REGEX)
      end

      # Rails params, not Rack's: they differ on query/body conflicts and JSON
      # bodies, and this has to key on the address the controller will email.
      def magic_link_email
        ActionDispatch::Request.new(env).params["email"].to_s.strip.downcase.presence
      end

      def agent_view_request?
        return false unless get? || head?

        agent_view_param? || (markdown_rendition_request? && !agent_pages_client?)
      end

      def org_directory_preview?
        (get? || head?) && normalized_path.match?(ORG_DIRECTORY_PREVIEW_PATH_REGEX)
      end

      private

      def agent_view_param?
        return false if query_string.blank?

        ActionDispatch::Request.new(env).query_parameters.key?("agent_view")
      rescue ActionDispatch::Http::Parameters::ParseError, Rack::Utils::InvalidParameterError
        query_string.to_s.match?(/(?:\A|&)agent_view=/i)
      end

      def markdown_rendition_request?
        normalized_path.end_with?(".md") || AgentPages::MarkdownPreference.preferred?(env["HTTP_ACCEPT"])
      end

      # Clients Agent Pages already serves outside the anonymous preview budget: authorized page
      # fetchers and enabled live agents. A Markdown URL or Accept header must not move them into it.
      def agent_pages_client?
        fetcher_header = "HTTP_#{AgentPages::Config.fetcher_auth_header.upcase.tr('-', '_')}"
        AgentPages::Config.valid_fetcher_key?(get_header(fetcher_header)) ||
          AgentPages::Config.matched_enabled_agent_token(user_agent).present?
      end

      # The router collapses slashes before matching, so `//magic_links` and `//api/pages` still route.
      def normalized_path
        ActionDispatch::Journey::Router::Utils.normalize_path(path)
      end
    end

    throttle("search_throttle", limit: 4, period: 1) do |request|
      if request.search_endpoint? && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("search_throttle_signed_in", limit: 20, period: 1) do |request|
      if request.search_endpoint? && user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("search_page_throttle_per_minute", limit: 30, period: 1.minute) do |request|
      if request.search_page? && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_throttle", limit: 2, period: 1) do |request|
      api_endpoint = request.path.starts_with?("/api/")
      if api_endpoint && request.get? && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_throttle_signed_in", limit: 4, period: 1) do |request|
      api_endpoint = request.path.starts_with?("/api/")
      if api_endpoint && request.get? && user_signed_in?(request) && !elevated_api_key?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_throttle_per_minute", limit: 25, period: 1.minute) do |request|
      api_endpoint = request.path.starts_with?("/api/")
      if api_endpoint && request.get? && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_throttle_signed_in_per_minute", limit: 40, period: 1.minute) do |request|
      api_endpoint = request.path.starts_with?("/api/")
      if api_endpoint && request.get? && user_signed_in?(request) && !elevated_api_key?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_key_throttle", limit: 4, period: 1) do |request|
      api_endpoint = request.path.starts_with?("/api/")
      if api_endpoint && request.get? && !elevated_api_key?(request)
        request.env["HTTP_API_KEY"].presence
      end
    end

    throttle("api_key_throttle_per_minute", limit: 40, period: 1.minute) do |request|
      api_endpoint = request.path.starts_with?("/api/")
      if api_endpoint && request.get? && !elevated_api_key?(request)
        request.env["HTTP_API_KEY"].presence
      end
    end

    throttle("api_key_single_resource_admin_throttle",
             limit: SINGLE_RESOURCE_ADMIN_READ_LIMIT,
             period: 1) do |request|
      if request.api_path? && request.get? &&
          !admin_api_key?(request) && single_resource_admin_api_key?(request)
        request.env["HTTP_API_KEY"].presence
      end
    end

    throttle("api_key_single_resource_admin_throttle_per_minute",
             limit: SINGLE_RESOURCE_ADMIN_READ_PER_MINUTE_LIMIT,
             period: 1.minute) do |request|
      if request.api_path? && request.get? &&
          !admin_api_key?(request) && single_resource_admin_api_key?(request)
        request.env["HTTP_API_KEY"].presence
      end
    end

    throttle("forgot_password_throttle", limit: 3, period: 1) do |request|
      if request.path.starts_with?("/users/password") && request.post?
        request.track_and_return_ip
      end
    end

    throttle("api_write_throttle", limit: 1, period: 1) do |request|
      if request.api_write?
        Honeycomb.add_field("user_api_key", request.env["HTTP_API_KEY"])
        unless elevated_api_key?(request)
          request.track_and_return_ip
        end
      end
    end

    throttle("api_write_key_throttle", limit: 1, period: 1) do |request|
      if request.api_write? && !elevated_api_key?(request)
        request.env["HTTP_API_KEY"].presence
      end
    end

    throttle("api_write_single_resource_admin_key_throttle",
             limit: SINGLE_RESOURCE_ADMIN_WRITE_LIMIT,
             period: 1) do |request|
      if request.api_write? && !admin_api_key?(request) && single_resource_admin_api_key?(request)
        request.env["HTTP_API_KEY"].presence
      end
    end

    throttle("api_write_single_resource_admin_account_throttle_per_minute",
             limit: SINGLE_RESOURCE_ADMIN_WRITE_PER_MINUTE_LIMIT,
             period: 1.minute) do |request|
      if request.api_write? && !admin_api_key?(request)
        single_resource_admin_user_id(request)
      end
    end

    throttle("ai_chats_throttle", limit: 10, period: 1.minute) do |request|
      if request.path.starts_with?("/ai_chats") && request.post?
        request.track_and_return_ip
      end
    end

    throttle("lead_submissions_throttle", limit: 5, period: 1.minute) do |request|
      if request.path == "/lead_submissions" && request.post?
        request.track_and_return_ip
      end
    end

    throttle("magic_links_create_throttle", limit: 5, period: 1.minute) do |request|
      request.track_and_return_ip if request.magic_link_create?
    end

    throttle("magic_links_create_throttle_per_hour", limit: 20, period: 1.hour) do |request|
      request.track_and_return_ip if request.magic_link_create?
    end

    throttle("magic_links_email_throttle", limit: 3, period: 10.minutes) do |request|
      request.magic_link_email if request.magic_link_create?
    end

    # No method check: Rails also routes HEAD to #show, so a GET-only rule could be sidestepped.
    throttle("magic_links_show_throttle", limit: 10, period: 1.minute) do |request|
      request.track_and_return_ip if request.magic_link_show?
    end

    throttle("magic_links_show_throttle_per_hour", limit: 30, period: 1.hour) do |request|
      request.track_and_return_ip if request.magic_link_show?
    end

    throttle("sitemap_throttle", limit: 10, period: 1.minute) do |request|
      if ENV["SITEMAP_RATE_LIMIT_ENABLED"] == "true" && request.path.starts_with?("/sitemap-")
        ip = request.track_and_return_ip
        ip unless GooglebotVerifier.googlebot?(ip)
      end
    end

    throttle("search_feed_content_throttle", limit: 10, period: 1.minute) do |request|
      if request.path.chomp("/") == "/search/feed_content" && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("search_feed_content_throttle_signed_in", limit: 60, period: 1.minute) do |request|
      if request.path.chomp("/") == "/search/feed_content" && user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_search_throttle", limit: 2, period: 1) do |request|
      if request.get? && request.path.chomp("/").match?(API_SEARCH_PATH_REGEX) && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_search_throttle_per_minute", limit: 10, period: 1.minute) do |request|
      if request.get? && request.path.chomp("/").match?(API_SEARCH_PATH_REGEX) && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_search_signed_in_throttle_per_minute", limit: 30, period: 1.minute) do |request|
      if request.get? &&
          request.path.chomp("/").match?(API_SEARCH_PATH_REGEX) &&
          user_signed_in?(request) &&
          !elevated_api_key?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_search_key_throttle_per_minute", limit: 30, period: 1.minute) do |request|
      if request.get? && request.path.chomp("/").match?(API_SEARCH_PATH_REGEX) && !elevated_api_key?(request)
        request.env["HTTP_API_KEY"].presence
      end
    end

    throttle("api_search_single_resource_admin_key_throttle_per_minute",
             limit: SINGLE_RESOURCE_ADMIN_SEARCH_PER_MINUTE_LIMIT,
             period: 1.minute) do |request|
      if request.get? &&
          request.path.chomp("/").match?(API_SEARCH_PATH_REGEX) &&
          !admin_api_key?(request) &&
          single_resource_admin_api_key?(request)
        request.env["HTTP_API_KEY"].presence
      end
    end

    throttle("calendar_throttle", limit: 20, period: 1.minute) do |request|
      if request.path.chomp("/") == "/calendar"
        request.track_and_return_ip
      end
    end

    throttle("new_article_throttle", limit: 10, period: 1.minute) do |request|
      if request.new_article_page? && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("api_users_throttle_per_minute", limit: 10, period: 1.minute) do |request|
      if request.api_users_read? && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("agent_view_preview_throttle_per_minute", limit: 30, period: 1.minute) do |request|
      if request.agent_view_request? && !verified_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("org_directory_preview_throttle_per_minute", limit: 30, period: 1.minute) do |request|
      if request.org_directory_preview? && !user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    throttle("org_directory_preview_signed_in_throttle_per_minute", limit: 60, period: 1.minute) do |request|
      if request.org_directory_preview? && user_signed_in?(request)
        request.track_and_return_ip
      end
    end

    # Removed edge-cached page throttling rules to reduce Redis overhead
    # These pages are edge-cached globally (signed-in vs signed-out only)
    # so Rack Attack rarely applies and wastes Redis resources:
    # - Homepage (/)
    # - Latest (/latest)
    # - Article pages (/:username/:slug)
    # - Tag pages (/t/:tag)
    #
    # Focus Rack Attack on dynamic, non-cached content only
  end
end
