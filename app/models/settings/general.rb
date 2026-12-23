module Settings
  class General < Base
    BANNER_USER_CONFIGS = %w[off logged_out_only all].freeze
    BANNER_PLATFORM_CONFIGS = %w[off all all_web desktop_web mobile_web mobile_app].freeze
    DEFAULT_EXPORT_IMAGES_MAX_SIZE_MB = 500
    MAX_EXPORT_IMAGES_MAX_SIZE_MB = 2_048

    self.table_name = "site_configs"
    SOCIAL_MEDIA_SERVICES = %w[
      twitter facebook github instagram twitch mastodon youtube linkedin bluesky
    ].freeze

    # Forem Team
    # [forem-fix] Remove channel name from Settings::General
    setting :article_published_slack_channel, type: :string, default: "activity"
    # AI confidence needed to auto-approve an appeal. Scores are capped at 1.0, so the 1.01 default
    # disables auto-approval and routes every appeal to human review; lower it to opt in.
    setting :appeal_auto_unflag_threshold,
            type: :float,
            default: 1.01,
            validates: { numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 1.01 } }

    # Meta
    setting :admin_action_taken_at, type: :datetime, default: Time.current

    # Core setup
    setting :waiting_on_first_user, type: :boolean, default: proc { !User.exists? }
    setting :app_domain, type: :string, default: ApplicationConfig["APP_DOMAIN"]

    # API Tokens
    setting :health_check_token, type: :string
    setting :video_encoder_key, type: :string

    # Emails
    setting :contact_email, type: :string, default: ApplicationConfig["DEFAULT_EMAIL"]
    setting :custom_email_footer, type: :string, validates: { email_safe_html: true }
    setting :periodic_email_digest, type: :integer, default: 2

    # Data Exports
    setting :export_images_max_size_mb,
            type: :integer,
            default: proc {
              configured = Integer(ApplicationConfig["EXPORT_IMAGES_MAX_SIZE_MB"].to_s, 10, exception: false)
              if configured&.positive?
                configured.clamp(1, MAX_EXPORT_IMAGES_MAX_SIZE_MB)
              else
                DEFAULT_EXPORT_IMAGES_MAX_SIZE_MB
              end
            },
            validates: {
              numericality: {
                only_integer: true,
                greater_than: 0,
                less_than_or_equal_to: MAX_EXPORT_IMAGES_MAX_SIZE_MB
              }
            }

    # Analytics and tracking
    setting :ga_analytics_4_id, type: :string, default: ApplicationConfig["GA_ANALYTICS_4_ID"]
    setting :ga_api_secret, type: :string, default: ApplicationConfig["GA_API_SECRET"]
    setting :cookie_banner_user_context, type: :string, default: "off", validates: {
      inclusion: { in: BANNER_USER_CONFIGS }
    }
    setting :coolie_banner_platform_context, type: :string, default: "off", validates: {
      inclusion: { in: BANNER_PLATFORM_CONFIGS }
    }

    # Ahoy Tracking
    setting :ahoy_tracking, type: :boolean, default: false

    # Master switch for emitting user lifecycle events to the Customer.io CDP
    # (DEV -> MLH Core sync). Per-account rollout is gated separately by the
    # :dev_core_user_sync feature flag.
    setting :customerio_cdp_enabled, type: :boolean, default: false

    # Images
    setting :main_social_image,
            type: :string,
            default: proc { URL.local_image("social-media-cover.png") },
            validates: { url: true }

    setting :favicon_url, type: :string, default: proc { URL.local_image("favicon.ico") }
    setting :logo_png,
            type: :string,
            default: proc { URL.local_image("icon.png") },
            validates: { url: true }

    setting :original_logo, type: :string
    setting :resized_logo, type: :string
    setting :resized_logo_aspect_ratio, type: :string

    setting :enable_video_upload, type: :boolean, default: false
    setting :enable_agent_sessions, type: :boolean, default: true
    setting :enable_ai_disclosure, type: :boolean, default: false
    setting :limit_post_creation_to_admins,
            type: :boolean,
            default: proc { FeatureFlag.enabled?(:limit_post_creation_to_admins) }
    setting :limit_comment_creation_to_admins, type: :boolean, default: false

    # Mascot
    setting :mascot_user_id, type: :integer, default: nil
    setting :mascot_image_url,
            type: :string,
            default: proc { URL.local_image("mascot.png") },
            validates: { url: true }
    setting :mascot_image_description, type: :string, default: lambda {
                                                                 I18n.t("models.settings.general.the_community_mascot")
                                                               }
    setting :mascot_footer_image_url, type: :string, validates: { url: true }
    setting :mascot_footer_image_width, type: :integer, default: 52
    setting :mascot_footer_image_height, type: :integer, default: 120

    # Meta keywords
    setting :meta_keywords, type: :hash, default: {
      default: nil,
      article: nil,
      tag: nil
    }

    # Monetization
    setting :stripe_api_key, type: :string, default: ApplicationConfig["STRIPE_SECRET_KEY"]
    setting :stripe_publishable_key, type: :string, default: ApplicationConfig["STRIPE_PUBLISHABLE_KEY"]
    # Billboard-related. Not sure this is the best place for it, but it's a start.
    setting :billboard_enabled_countries, type: :hash, default: Geolocation::DEFAULT_ENABLED_COUNTRIES, validates: {
      enabled_countries_hash: true
    }

    # Regions (ISO 3166 codes such as "US", "CA" or "US-CA") where signed-out visitors may be
    # given an anonymous identifier in their browser's localStorage, along with a tally of the
    # tags on the articles they read. Delivered to the browser through billboard responses
    # (see BillboardsController#anonymous_tracking_allowed? and
    # app/javascript/utilities/anonymousVisitor.js).
    #
    # This exists so we can serve better content to anonymous readers. It is empty (off
    # everywhere) by default, and admins are responsible for only listing regions where it is
    # lawful to store an identifier on a visitor's device without asking first:
    #
    # - Many jurisdictions (e.g. the EU/EEA and UK under GDPR + ePrivacy) treat a persistent
    #   localStorage identifier like a cookie: it needs prior consent unless strictly necessary.
    #   Do NOT list such regions unless the flow is first gated on the cookie banner
    #   (localStorage "cookie_status" === "allowed"), which this setting alone does not do.
    # - If this data is ever used for ads (e.g. billboard targeting), it must be allowed for
    #   advertising in each listed region and/or compatible with the cookie banner, and the
    #   privacy policy should say so.
    # - Removing a region stops new identifiers from being created there, but does not clear
    #   identifiers browsers already have; that needs a client-side change.
    # - Signed-out visitors are only geolocated to countries in Fastly's
    #   `active_geofencing_regions` edge dictionary (config/fastly/snippets/client_geolocation.vcl).
    #   A region missing from that dictionary never matches here.
    setting :geos_with_allowed_anonymous_tracking, type: :array, default: %w[]

    # Newsletter
    # <https://mailchimp.com/developer/>
    setting :mailchimp_api_key, type: :string, default: ApplicationConfig["MAILCHIMP_API_KEY"]
    setting :mailchimp_newsletter_id, type: :string, default: ""
    setting :mailchimp_tag_moderators_id, type: :string, default: ""
    setting :mailchimp_community_moderators_id, type: :string, default: ""
    # Mailchimp webhook secret. Part of the callback URL in the Mailchimp settings.
    # <https://mailchimp.com/developer/guides/about-webhooks/#Webhooks_security>
    setting :mailchimp_incoming_webhook_secret, type: :string, default: ""

    # Onboarding
    setting :suggested_tags, type: :array, default: %w[]
    setting :display_sidebar_onboarding_checklist, type: :boolean, default: false

    # Social Media
    setting :social_media_handles, type: :hash, default: {
      twitter: nil,
      facebook: nil,
      github: nil,
      instagram: nil,
      twitch: nil,
      mastodon: nil,
      youtube: nil,
      linkedin: nil,
      bluesky: nil
    }
    setting :twitter_hashtag, type: :string

    # Tags
    setting :display_sidebar_active_discussions, type: :boolean, default: true
    setting :sidebar_tags, type: :array, default: %w[]

    # Broadcast
    setting :welcome_notifications_live_at, type: :date

    # Credits
    setting :credit_prices_in_cents, type: :hash, default: {
      small: 500,
      medium: 400,
      large: 300,
      xlarge: 250
    }

    # Push Notifications
    setting :push_notifications_ios_pem, type: :string

    # Feed
    setting :feed_pinned_article_id, type: :integer, validates: {
      existing_published_article_id: true, allow_nil: true
    }

    # Onboarding newsletter
    setting :onboarding_newsletter_content, type: :markdown
    setting :onboarding_newsletter_content_processed_html
    setting :onboarding_newsletter_opt_in_head
    setting :onboarding_newsletter_opt_in_subhead

    setting :geos_with_allowed_default_email_opt_in, type: :array, default: %w[]

    setting :default_content_language, type: :string, default: "en",
                                       validates: { inclusion: Languages::Detection.codes }

    # Algolia
    setting :algolia_application_id, type: :string, default: ApplicationConfig["ALGOLIA_APPLICATION_ID"]
    setting :algolia_api_key, type: :string, default: ApplicationConfig["ALGOLIA_API_KEY"]
    setting :algolia_search_only_api_key, type: :string, default: ApplicationConfig["ALGOLIA_SEARCH_ONLY_API_KEY"]
    setting :display_algolia_branding, type: :boolean, default: ApplicationConfig["ALGOLIA_DISPLAY_BRANDING"] == "true"

    # Org features
    setting :org_features_cta_text, type: :string,
            default: "This is a premium feature. Contact our partnerships team to learn more."
    setting :org_features_cta_url, type: :string

    # High-water mark (ISO8601 date string) for Badges::AwardContributorFromGithub.
    # It records the most recent "merged before" date the job has already scanned
    # for candidate PR authors. Hourly runs only scan merged PRs from this date
    # forward, then advance it, so the job never re-reads the full repo history.
    # Blank means "not yet backfilled" - the rake task does the one-time full
    # history walk and sets this; until then, hourly runs fall back to a short
    # recent window so a fresh instance still works.
    setting :github_contributor_prs_scanned_through, type: :string, default: ""

    # User ids (as strings) whose per-user merged-PR search in
    # Badges::AwardContributorFromGithub has not completed yet - e.g. the run ran
    # out of Search API budget after awarding them a baseline badge. Hourly runs
    # retry these before applying the "already holds a badge" skip, and an id is
    # removed only once its search completes (or can no longer change anything).
    setting :github_contributor_pending_pr_search_user_ids, type: :array, default: %w[]

    # Agent Pages & Agent Billboards (global across subforems and synced to Fastly Edge Dictionary).
    # All live routing switches default to off/empty so deploying has zero effect on traffic until
    # an admin explicitly enables individual user agents in Admin Config.
    GLOBAL_AGENT_PAGE_SETTINGS = {
      agent_pages_enabled: :boolean,
      public_markdown_enabled: :boolean,
      agent_pages_preview_enabled: :boolean,
      agent_pages_enabled_user_agents: :array,
      agent_pages_custom_user_agents: :array,
      agent_pages_html_user_agents: :array,
      agent_pages_allowed_path_prefixes: :array,
      agent_pages_ad_mode: :string,
      agent_pages_billboard_insert_after_paragraph: :integer,
      agent_pages_external_decision_url: :string,
      agent_pages_external_confirm_url: :string,
      agent_pages_external_decision_timeout_ms: :integer,
      agent_pages_external_provider_name: :string
    }.freeze

    setting :agent_pages_enabled, type: :boolean, default: false
    setting :public_markdown_enabled, type: :boolean, default: false
    setting :agent_pages_preview_enabled, type: :boolean, default: true
    setting :agent_pages_enabled_user_agents, type: :array, default: %w[]
    setting :agent_pages_custom_user_agents, type: :array, default: %w[]
    setting :agent_pages_html_user_agents, type: :array, default: AgentPages::AgentRegistry::DEFAULT_HTML_TOKENS
    setting :agent_pages_allowed_path_prefixes, type: :array, default: %w[]
    setting :agent_pages_ad_mode,
            type: :string,
            default: AgentPages::Config::DEFAULT_AD_MODE,
            validates: { inclusion: { in: AgentPages::Config::AD_MODES } }
    setting :agent_pages_billboard_insert_after_paragraph,
            type: :integer,
            default: AgentPages::Config::DEFAULT_INSERT_AFTER_PARAGRAPH,
            validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 50 } }
    setting :agent_pages_external_decision_url,
            type: :string,
            default: "",
            validates: { format: { with: %r{\Ahttps://[^\s]+\z}i }, allow_blank: true }
    setting :agent_pages_external_confirm_url,
            type: :string,
            default: "",
            validates: { format: { with: %r{\Ahttps://[^\s]+\z}i }, allow_blank: true }
    setting :agent_pages_external_decision_timeout_ms,
            type: :integer,
            default: AgentPages::Config::DEFAULT_EXTERNAL_TIMEOUT_MS,
            validates: {
              numericality: { only_integer: true, greater_than_or_equal_to: 25, less_than_or_equal_to: 2_000 }
            }
    setting :agent_pages_external_provider_name, type: :string, default: ""

    def self.export_images_max_size_bytes
      export_images_max_size_mb.megabytes
    end

    def self.algolia_search_enabled?
      algolia_application_id.present? && algolia_search_only_api_key.present? && algolia_api_key.present?
    end

    def self.custom_newsletter_configured?
      onboarding_newsletter_content_processed_html.present? &&
        onboarding_newsletter_opt_in_head.present? &&
        onboarding_newsletter_opt_in_subhead.present?
    end

    def self.social_media_services
      SOCIAL_MEDIA_SERVICES.index_with do |name|
        social_media_handles[name]
      end
    end

    class << self
      # 1) grab the DSL‐generated setter
      alias_method :__orig_set_resized_logo, :set_resized_logo
    
      # 2) override it in the singleton class
      def set_resized_logo(value, subforem_id: nil)
        # a) write the URL as normal
        __orig_set_resized_logo(value, subforem_id: subforem_id)
    
        # b) compute & persist the ratio
        if value.present?
          begin
            if (w, h = FastImage.size(value))
              set_resized_logo_aspect_ratio("#{w} / #{h}", subforem_id: subforem_id)
            end
          rescue StandardError => e
            Rails.logger.warn("[Settings::General] FastImage failed for #{value}: #{e.message}")
          end
        end
    
        # c) return the raw value
        value
      end

      # Appeal assessments run in Sidekiq (Appeals::AiReviewWorker), where RequestStore has no
      # subforem_id, so store the threshold globally (subforem_id: nil) even when saved from a
      # subforem-scoped admin request.
      def set_appeal_auto_unflag_threshold(value, subforem_id: nil) # rubocop:disable Lint/UnusedMethodArgument
        record = find_by(var: "appeal_auto_unflag_threshold", subforem_id: nil) ||
          new(var: "appeal_auto_unflag_threshold", subforem_id: nil)
        record.value = convert_string_to_value_type(:float, value)
        record.save!
        where(var: "appeal_auto_unflag_threshold").where.not(subforem_id: nil).delete_all
        clear_cache
        value
      end

      def appeal_auto_unflag_threshold=(value)
        set_appeal_auto_unflag_threshold(value)
      end

      # Data exports run in Sidekiq (ExportContentWorker), where RequestStore has no
      # subforem_id, so store the image export size limit globally (subforem_id: nil)
      # even when saved from a subforem-scoped admin request.
      def set_export_images_max_size_mb(value, subforem_id: nil) # rubocop:disable Lint/UnusedMethodArgument
        record = find_by(var: "export_images_max_size_mb", subforem_id: nil) ||
          new(var: "export_images_max_size_mb", subforem_id: nil)
        parsed = value.is_a?(Integer) ? value : Integer(value.to_s.strip, 10, exception: false)
        record.value = parsed.nil? ? value : parsed
        record.save!
        where(var: "export_images_max_size_mb").where.not(subforem_id: nil).delete_all
        clear_cache
        value
      end

      def export_images_max_size_mb=(value)
        set_export_images_max_size_mb(value)
      end

      alias __orig_set_limit_post_creation_to_admins set_limit_post_creation_to_admins

      # Updates the limit_post_creation_to_admins setting, preserving subforem independence
      # while keeping the legacy global FeatureFlag synchronized for unscoped updates.
      #
      # @param value [Boolean, String, Integer, nil] the new boolean value to persist
      # @param subforem_id [Integer, nil] optional subforem scope
      # @return [Object] the raw value passed in
      def set_limit_post_creation_to_admins(value, subforem_id: nil)
        effective_subforem_id =
          subforem_id || RequestStore.store[:subforem_id] || RequestStore.store[:default_subforem_id]
        if effective_subforem_id.present? && !exists?(var: "limit_post_creation_to_admins", subforem_id: nil)
          __orig_set_limit_post_creation_to_admins(
            FeatureFlag.enabled?(:limit_post_creation_to_admins),
            subforem_id: nil,
          )
        end

        __orig_set_limit_post_creation_to_admins(value, subforem_id: subforem_id)

        if effective_subforem_id.nil?
          if convert_string_to_value_type(:boolean, value)
            FeatureFlag.enable(:limit_post_creation_to_admins)
          else
            FeatureFlag.disable(:limit_post_creation_to_admins)
          end
        end

        Spaces::BustCachesForSpaceChangeWorker.perform_async
        value
      end

      # Assigns the limit_post_creation_to_admins setting using the current request scope.
      #
      # @param value [Boolean, String, Integer, nil] the new boolean value to persist
      # @return [Object] the raw value passed in
      def limit_post_creation_to_admins=(value)
        set_limit_post_creation_to_admins(value)
      end

      # Agent page settings drive Fastly edge dictionary syncs (which run in Sidekiq / rake
      # without a request subforem) and service-wide edge routing, so always persist them
      # globally (`subforem_id: nil`) and clean up any subforem-scoped shadows.
      GLOBAL_AGENT_PAGE_SETTINGS.each do |setting_key, setting_type|
        define_method(:"set_#{setting_key}") do |value, subforem_id: nil|
          _ = subforem_id
          var_name = setting_key.to_s
          record = find_by(var: var_name, subforem_id: nil) || new(var: var_name, subforem_id: nil)
          record.value = normalize_global_agent_setting_value(setting_type, value)
          record.save!
          where(var: var_name).where.not(subforem_id: nil).delete_all
          clear_cache
          value
        end

        define_method(:"#{setting_key}=") do |value|
          public_send(:"set_#{setting_key}", value)
        end
      end

      private

      def normalize_global_agent_setting_value(setting_type, value)
        case setting_type
        when :array
          items = value.is_a?(Array) ? value : convert_string_to_value_type(:array, value.to_s)
          Array(items).map { |entry| entry.to_s.strip }.compact_blank.uniq
        when :boolean
          convert_string_to_value_type(:boolean, value)
        when :integer
          value.nil? ? nil : convert_string_to_value_type(:integer, value)
        else
          value.to_s.strip
        end
      end
    end
  end
end
