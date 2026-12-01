namespace :fastly do
  desc "Update Fastly configs"
  task update_configs: :environment do
    next if ENV["SKIP_FASTLY_CONFIG_UPDATE"] == "true"

    if %w[FASTLY_API_KEY FASTLY_SERVICE_ID].any? { |cred| ApplicationConfig[cred].blank? }
      Rails.logger.info("Fastly not configured. Please set FASTLY_API_KEY, FASTLY_SERVICE_ID in your environment.")
      next
    end

    FastlyConfig::Update.call
    result = FastlyConfig::AgentRoutingDictionarySync.call
    raise "Fastly agent routing sync failed: #{result.error}" unless result.success?
  end

  desc "Sync Agent Pages routing settings to the Fastly Edge Dictionary"
  task sync_agent_routing: :environment do
    if %w[FASTLY_API_KEY FASTLY_SERVICE_ID].any? { |cred| ApplicationConfig[cred].blank? }
      Rails.logger.info("Fastly not configured. Please set FASTLY_API_KEY, FASTLY_SERVICE_ID in your environment.")
      next
    end

    result = FastlyConfig::AgentRoutingDictionarySync.call
    Rails.logger.info("Agent routing Fastly dictionary sync: #{result.to_h}")
    raise "Fastly agent routing sync failed: #{result.error}" unless result.success?
  end
end
