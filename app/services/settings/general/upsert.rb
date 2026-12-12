module Settings
  class General
    module Upsert
      PARAMS_TO_BE_CLEANED = %i[sidebar_tags suggested_tags].freeze
      TAG_PARAMS = %w[sidebar_tags suggested_tags].freeze
      AGENT_ROUTING_FASTLY_KEYS = %w[
        agent_pages_enabled
        public_markdown_enabled
        agent_pages_enabled_user_agents
        agent_pages_custom_user_agents
        agent_pages_html_user_agents
      ].freeze

      def self.call(settings)
        params_to_clean = settings.except(:logo)

        if settings[:logo].present?
          logo_uploader = upload_logo(settings[:logo])
          logo_settings = { original_logo: logo_uploader.url, resized_logo: logo_uploader.resized_logo.url }
          params_to_clean = params_to_clean.merge(logo_settings)
        end

        cleaned_params = clean_params(params_to_clean)
        anonymous_tracking_geos = ::Settings::General.geos_with_allowed_anonymous_tracking
        previous_fastly_agent_entries = AgentPages::Config.fastly_dictionary_entries
        result = ::Settings::Upsert.call(cleaned_params, ::Settings::General)
        # Reconcile persisted Fastly routing changes even if an unrelated key failed validation.
        sync_fastly_agent_routing_if_needed(cleaned_params, previous_fastly_agent_entries)
        return result unless result.success?

        create_tags_if_necessary(settings)
        if ::Settings::General.geos_with_allowed_anonymous_tracking != anonymous_tracking_geos
          purge_billboard_responses
        end
        result
      end

      def self.sync_fastly_agent_routing_if_needed(cleaned_params, previous_entries)
        keys = cleaned_params.keys.map(&:to_s)
        return unless (keys & AGENT_ROUTING_FASTLY_KEYS).any?
        return if AgentPages::Config.fastly_dictionary_entries == previous_entries
        return if ApplicationConfig["FASTLY_API_KEY"].blank? || ApplicationConfig["FASTLY_SERVICE_ID"].blank?

        AgentPages::SyncFastlyRoutingWorker.perform_async
      end

      # Billboard responses tell browsers whether their region allows anonymous tracking, so
      # cached ones must go when the allowed regions change, or a removed region would keep
      # getting the go-ahead until they expire.
      def self.purge_billboard_responses
        EdgeCache::PurgeByKey.call(BillboardPlacementAreaConfig::RESPONSES_SURROGATE_KEY)
      end

      def self.clean_params(settings)
        PARAMS_TO_BE_CLEANED.each do |param|
          settings[param] = settings[param]&.downcase&.delete(" ") if settings[param]
        end
        settings[:credit_prices_in_cents]&.transform_values!(&:to_i)
        settings[:billboard_enabled_countries]&.transform_values!(&:to_sym)
        settings
      end

      # Bulk create tags if they should exist.
      # This is an acts-as-taggable-on as used on saving of an Article, etc.
      def self.create_tags_if_necessary(settings)
        return unless (settings.keys & TAG_PARAMS).any?

        create_sidebar_tags
        create_suggested_tags
      end

      def self.create_sidebar_tags
        Tag.find_or_create_all_with_like_by_name(Settings::General.sidebar_tags)
      end

      def self.create_suggested_tags
        suggested = Tag.find_or_create_all_with_like_by_name(Settings::General.suggested_tags)
        Tag.where(suggested: true).update_all(suggested: false)
        Tag.where(id: suggested).update_all(suggested: true)
      end

      def self.upload_logo(image)
        LogoUploader.new.tap do |uploader|
          uploader.store!(image)
        end
      end

      private_class_method :upload_logo
    end
  end
end
