class AgentPageReadRollupWorker
  include Sidekiq::Job

  # Each run also covers the previous days, so a day missed by a failed run, or by a retry that
  # crossed midnight, is picked up by the next one. Days already compacted have nothing to merge.
  DAYS_COVERED = 7

  sidekiq_options queue: :low_priority

  def perform
    newest_day = Date.current - 32.days
    DAYS_COVERED.times { |days| AgentPageReadRollup.rollup(newest_day - days) }
  end
end
