namespace :fastly do
  desc "Update Fastly configs"
  task update_configs: :environment do
    unless ENV["SKIP_FASTLY_CONFIG_UPDATE"] == "true"
      fastly_credentials = %w[
        FASTLY_API_KEY
        FASTLY_SERVICE_ID
      ]

      if fastly_credentials.any? { |cred| ApplicationConfig[cred].blank? }
        Rails.logger.info(
          "Fastly not configured. Please set #{fastly_credentials.join(', ')} in your environment.",
        )

        next
      end

      FastlyConfig::Update.call
      FastlyConfig::AgentRoutingDictionarySync.call
    end
  end

  desc "Sync Agent Pages routing settings to the Fastly Edge Dictionary"
  task sync_agent_routing: :environment do
    fastly_credentials = %w[
      FASTLY_API_KEY
      FASTLY_SERVICE_ID
    ]

    if fastly_credentials.any? { |cred| ApplicationConfig[cred].blank? }
      Rails.logger.info(
        "Fastly not configured. Please set #{fastly_credentials.join(', ')} in your environment.",
      )
      next
    end

    result = FastlyConfig::AgentRoutingDictionarySync.call
    Rails.logger.info(
      "Agent routing Fastly dictionary sync: status=#{result.status} " \
      "added=#{result.added} updated=#{result.updated} deleted=#{result.deleted}",
    )
    raise "Fastly agent routing sync failed: #{result.error}" unless result.success?
  end
end
