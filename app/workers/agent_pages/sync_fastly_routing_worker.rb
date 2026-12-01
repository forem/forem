module AgentPages
  class SyncFastlyRoutingWorker
    include Sidekiq::Job

    class SyncError < StandardError; end

    # Serialize live reconciliations with `until_and_while_executing` so two jobs
    # cannot race on Fastly Edge Dictionary mutations, while still allowing new
    # setting changes saved mid-run to enqueue and reschedule a follow-up sync.
    sidekiq_options queue: :low_priority,
                    retry: 5,
                    lock: :until_and_while_executing,
                    lock_ttl: 120,
                    on_conflict: { client: :log, server: :reschedule }

    def perform
      result = FastlyConfig::AgentRoutingDictionarySync.call
      return if result.success?

      message = "[AgentPages::SyncFastlyRoutingWorker] status=#{result.status} error=#{result.error}"
      Rails.logger.warn(message)
      raise SyncError, message
    end
  end
end
