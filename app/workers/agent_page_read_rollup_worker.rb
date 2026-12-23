class AgentPageReadRollupWorker
  include Sidekiq::Job

  sidekiq_options queue: :low_priority

  def perform
    AgentPageReadRollup.rollup(Date.current - 32.days)
  end
end
