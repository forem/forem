class AgentPageReadRollupWorker
  include Sidekiq::Job

  # The daily run enqueues a job per day, so each retries its own day without holding up the
  # others. Covering the previous days catches up on missed runs: days already compacted have
  # nothing to merge.
  DAYS_COVERED = 7

  sidekiq_options queue: :low_priority

  def perform(day = nil)
    return AgentPageReadRollup.rollup(Date.iso8601(day)) if day

    newest_day = Date.current - 32.days
    DAYS_COVERED.times { |days| self.class.perform_async((newest_day - days).iso8601) }
  end
end
