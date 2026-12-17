module FastlyConfig
  # Ensures managed Fastly Edge Dictionaries exist on the service before VCL snippets
  # that reference them via `table.lookup(...)` are uploaded and compiled.
  class Dictionaries < Base
    MANAGED_DICTIONARIES = [AgentPages::Config::DICTIONARY_NAME].freeze

    def self.managed_names
      MANAGED_DICTIONARIES
    end

    private

    def get_updated_files(files: nil) # rubocop:disable Lint/UnusedMethodArgument
      MANAGED_DICTIONARIES.select { |name| find_dictionary(name).nil? }
    end

    def upsert_config(new_version, dictionary_name)
      dictionary = fastly.create(
        Fastly::Dictionary,
        service_id: ApplicationConfig["FASTLY_SERVICE_ID"],
        version: new_version.number,
        name: dictionary_name,
      )
      log_to_datadog("create", dictionary, new_version)
      true
    end

    def find_dictionary(dictionary_name)
      fastly.get_dictionary(ApplicationConfig["FASTLY_SERVICE_ID"], active_version.number, dictionary_name)
    rescue Fastly::Error => e
      error_message = JSON.parse(e.message)
      raise e unless error_message["msg"] == "Record not found"

      nil
    end

    def log_to_datadog(update_type, dictionary, new_version)
      tags = [
        "dictionary_update_type:#{update_type}",
        "dictionary_name:#{dictionary.name}",
        "new_version:#{new_version.number}",
      ]

      ForemStatsClient.increment("fastly.dictionaries", tags: tags)
    end
  end
end
