module AgentPages
  # Central configuration reader for Agent Pages and Agent Billboards.
  #
  # All runtime switches default to off/empty so deploying this code changes
  # nothing for live human or agent traffic until an admin explicitly enables
  # individual agents in `/admin/customization/config`.
  class Config
    DICTIONARY_NAME = "forem_agent_routing".freeze
    PREVIEW_PARAM = "agent_view".freeze
    VALID_PREVIEW_VALUES = %w[1 true md markdown html auto].freeze
    AD_MODES = %w[billboards_only billboards_first external_first external_only none].freeze
    DEFAULT_AD_MODE = "billboards_only".freeze
    DEFAULT_INSERT_AFTER_PARAGRAPH = 2
    DEFAULT_EXTERNAL_TIMEOUT_MS = 150

    # Non-content paths that should never be rendered as agent pages (mirrors the
    # exclusion regex in `config/fastly/snippets/agent_page_routing.vcl`).
    EXCLUDED_PATH_PREFIXES = %w[
      /api
      /admin
      /assets
      /packs
      /rails
      /sidekiq
      /users
      /bb
      /bb_tabulations
      /ahoy
      /search
      /stories
      /sidebars
      /async_info
      /notifications
      /reactions
      /comments
      /follows
      /internal
      /sitemaps
      /sitemap-
      /up
      /health
      /favicon.ico
      /robots.txt
      /llms.txt
      /manifest.json
      /serviceworker.js
    ].freeze

    EXCLUDED_EXTENSION_REGEX = /\.(?:js|css|png|jpe?g|gif|webp|svg|ico|woff2?|ttf|eot|xml|json|txt|rss|atom|map)\z/i

    class << self
      def enabled?
        Settings::General.agent_pages_enabled
      end

      def preview_enabled?
        Settings::General.agent_pages_preview_enabled
      end

      def enabled_user_agents
        normalize_token_list(Settings::General.agent_pages_enabled_user_agents)
      end

      def custom_user_agents
        normalize_token_list(Settings::General.agent_pages_custom_user_agents)
      end

      def html_user_agents
        normalize_token_list(Settings::General.agent_pages_html_user_agents)
      end

      def allowed_path_prefixes
        Array(Settings::General.agent_pages_allowed_path_prefixes)
          .map { |prefix| normalize_path_prefix(prefix) }
          .compact_blank
          .uniq
      end

      def ad_mode
        mode = Settings::General.agent_pages_ad_mode.to_s
        AD_MODES.include?(mode) ? mode : DEFAULT_AD_MODE
      end

      def insert_after_paragraph
        val = Settings::General.agent_pages_billboard_insert_after_paragraph.to_i
        val.clamp(0, 50)
      end

      def external_decision_url
        Settings::General.agent_pages_external_decision_url.to_s.strip.presence
      end

      def external_confirm_url
        Settings::General.agent_pages_external_confirm_url.to_s.strip.presence
      end

      def external_decision_timeout_ms
        val = Settings::General.agent_pages_external_decision_timeout_ms.to_i
        val.positive? ? val.clamp(25, 2_000) : DEFAULT_EXTERNAL_TIMEOUT_MS
      end

      def external_provider_name
        Settings::General.agent_pages_external_provider_name.to_s.strip.presence || "external"
      end

      def external_api_key
        ApplicationConfig["AGENT_PAGES_EXTERNAL_API_KEY"].presence
      end

      def external_api_auth_header
        ApplicationConfig["AGENT_PAGES_EXTERNAL_API_AUTH_HEADER"].presence || "x-agent-publisher-key"
      end

      def fetcher_key
        ApplicationConfig["AGENT_PAGES_FETCHER_KEY"].presence
      end

      def fetcher_auth_header
        ApplicationConfig["AGENT_PAGES_FETCHER_AUTH_HEADER"].presence || "X-Forem-Agent-Fetcher-Key"
      end

      def external_provider_configured?
        external_decision_url.present? && external_decision_url.start_with?("https://")
      end

      def excluded_path?(path)
        return true if path.blank?

        native = ForemNative.agent_pages_excluded_path(path)
        return native unless native.nil?

        legacy_excluded_path?(path)
      end

      def path_allowed?(path)
        return false if excluded_path?(path)

        prefixes = allowed_path_prefixes
        return true if prefixes.empty?

        normalized = path.to_s.downcase
        prefixes.any? { |prefix| normalized == prefix || normalized.start_with?(prefix) }
      end

      # Returns the matched canonical agent token (from the built-in registry or custom list)
      # when live agent routing is enabled and the User-Agent is enabled; otherwise nil.
      def matched_enabled_agent_token(user_agent)
        return unless enabled?
        return if user_agent.blank?

        ua = user_agent.to_s
        custom_agents = custom_user_agents
        if custom_agents.any?
          ua_downcased = ua.downcase
          # Match exact lowercased User-Agent identically to `table.lookup(forem_agent_routing, "ua:" + ua_lower)`
          # in `agent_page_routing.vcl` so Fastly and Rails always classify custom UAs identically.
          return ua_downcased if custom_agents.include?(ua_downcased)
        end

        enabled_tokens = enabled_user_agents
        return if enabled_tokens.empty?

        entry = AgentRegistry.match_user_agent(ua)
        return unless entry
        return entry.token if enabled_tokens.include?("*") || enabled_tokens.include?(entry.token)

        nil
      end

      def html_preferred_agent?(agent_token)
        return false if agent_token.blank?

        html_user_agents.include?(agent_token.to_s.downcase)
      end

      def valid_fetcher_key?(candidate)
        expected = fetcher_key
        return false if expected.blank? || candidate.blank?

        candidate_str = candidate.to_s
        return false unless candidate_str.bytesize == expected.bytesize

        ActiveSupport::SecurityUtils.secure_compare(candidate_str, expected)
      end

      # Builds the exact desired key/value map for the Fastly `forem_agent_routing`
      # Edge Dictionary. Contains only non-secret routing flags.
      def fastly_dictionary_entries
        entries = {}
        entries["__fetcher_enabled__"] = "1" if fetcher_key.present?
        entries["__public_markdown__"] = "1" if Settings::General.public_markdown_enabled

        active_builtin = enabled_user_agents
        active_custom = custom_user_agents
        return entries unless enabled? && (active_builtin.any? || active_custom.any?)

        entries["__enabled__"] = "1"

        if active_builtin.include?("*")
          entries["__all_known__"] = "1"
        else
          active_builtin.each do |token|
            entries[token] = "1" if AgentRegistry.find(token)
          end
        end

        active_custom.each do |custom_ua|
          entries["ua:#{custom_ua}"] = "1" if custom_ua.bytesize <= 240
        end

        html_user_agents.each do |token|
          entries["html:#{token}"] = "1" if token.bytesize <= 240
        end

        entries
      end

      private

      def legacy_excluded_path?(path)
        normalized = path.to_s.downcase
        return true if EXCLUDED_EXTENSION_REGEX.match?(normalized)

        EXCLUDED_PATH_PREFIXES.any? do |prefix|
          if prefix.end_with?("-") || prefix.include?(".")
            normalized.start_with?(prefix)
          else
            normalized == prefix || normalized.start_with?("#{prefix}/")
          end
        end
      end

      def normalize_token_list(raw)
        return [] if raw.blank?

        Array(raw)
          .map { |item| item.to_s.strip.downcase }
          .compact_blank
          .uniq
      end

      def normalize_path_prefix(prefix)
        cleaned = prefix.to_s.strip.downcase
        return "" if cleaned.blank?

        cleaned.start_with?("/") ? cleaned : "/#{cleaned}"
      end
    end
  end
end
