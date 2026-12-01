module AgentPages
  class SyncFastlyRoutingWorker
    include Sidekiq::Job

    sidekiq_options queue: :low_priority,
                    retry: 5,
                    lock: :until_executing,
                    on_conflict: :replace

    def perform
      result = FastlyConfig::AgentRoutingDictionarySync.call
      return if result.success?

      Rails.logger.warn(
        "[AgentPages::SyncFastlyRoutingWorker] status=#{result.status} error=#{result.error}",
      )
    end
  end
end
