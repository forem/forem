module FastlyConfig
  # Syncs in-app Agent Pages routing settings (`AgentPages::Config.fastly_dictionary_entries`)
  # to the live `forem_agent_routing` Fastly Edge Dictionary.
  #
  # Edge Dictionary item mutations take effect globally within seconds without cloning
  # or activating a new Fastly service version.
  class AgentRoutingDictionarySync
    MAX_RECONCILE_PASSES = 2

    Result = Data.define(:status, :added, :updated, :deleted, :error) do
      def success?
        status == :synced || status == :skipped
      end
    end

    def self.call(fastly: nil)
      new(fastly: fastly).call
    end

    def initialize(fastly: nil)
      @api_key = ApplicationConfig["FASTLY_API_KEY"]
      @service_id = ApplicationConfig["FASTLY_SERVICE_ID"]
      @fastly = fastly
    end

    def call
      return skipped_result if @api_key.blank? || @service_id.blank?

      dictionary = fetch_dictionary
      unless dictionary
        return Result.new(
          status: :missing_dictionary,
          added: 0,
          updated: 0,
          deleted: 0,
          error: "Fastly dictionary '#{dictionary_name}' not found",
        )
      end

      added, updated, deleted = reconcile_dictionary(dictionary)

      ForemStatsClient.increment(
        "fastly.agent_routing_dictionary.sync",
        tags: ["added:#{added}", "updated:#{updated}", "deleted:#{deleted}"],
      )

      Result.new(status: :synced, added: added, updated: updated, deleted: deleted, error: nil)
    rescue Fastly::Error => e
      Rails.logger.error("[FastlyConfig::AgentRoutingDictionarySync] Fastly API error: #{e.message}")
      Result.new(status: :error, added: 0, updated: 0, deleted: 0, error: e.message)
    end

    private

    def fastly
      @fastly ||= Fastly.new(api_key: @api_key)
    end

    def dictionary_name
      AgentPages::Config::DICTIONARY_NAME
    end

    def fetch_dictionary
      service = fastly.get_service(@service_id)
      active_version = service.versions.reverse_each.detect(&:active?)
      return unless active_version

      fastly.get_dictionary(@service_id, active_version.number, dictionary_name)
    rescue Fastly::Error => e
      parsed = begin
        JSON.parse(e.message)
      rescue JSON::ParserError
        {}
      end
      raise e unless parsed["msg"] == "Record not found"

      nil
    end

    def upsert_desired_items(dictionary, desired, existing_items)
      added = 0
      updated = 0

      desired.each do |key, value|
        existing = existing_items[key]
        if existing.nil?
          fastly.create_dictionary_item(
            service_id: @service_id,
            dictionary_id: dictionary.id,
            item_key: key,
            item_value: value,
          )
          added += 1
        elsif existing.item_value != value
          existing.item_value = value
          fastly.update_dictionary_item(existing)
          updated += 1
        end
      end

      [added, updated]
    end

    def reconcile_dictionary(dictionary)
      total_added = 0
      total_updated = 0
      total_deleted = 0

      MAX_RECONCILE_PASSES.times do
        desired = current_desired_entries
        existing_items = dictionary.items.index_by(&:item_key)

        added, updated = upsert_desired_items(dictionary, desired, existing_items)
        total_added += added
        total_updated += updated

        # Re-read desired entries before deleting so an overlapping re-enable cannot
        # have its freshly-required keys (such as `__enabled__`) deleted by a stale pass.
        latest_desired = current_desired_entries
        protected_keys = desired.keys | latest_desired.keys
        total_deleted += delete_stale_items(protected_keys, existing_items)

        break if latest_desired == desired
      end

      [total_added, total_updated, total_deleted]
    end

    def current_desired_entries
      Settings::General.clear_cache
      AgentPages::Config.fastly_dictionary_entries
    end

    def delete_stale_items(protected_keys, existing_items)
      deleted = 0

      existing_items.each do |key, item|
        next if protected_keys.include?(key)

        deleted_ok = fastly.delete_dictionary_item(item)
        raise Fastly::Error, "Failed to delete Fastly dictionary item '#{key}'" unless deleted_ok

        deleted += 1
      end

      deleted
    end

    def skipped_result
      Result.new(status: :skipped, added: 0, updated: 0, deleted: 0, error: nil)
    end
  end
end
