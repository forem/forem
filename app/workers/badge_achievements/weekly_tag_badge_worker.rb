module BadgeAchievements
  class WeeklyTagBadgeWorker
    include Sidekiq::Job

    sidekiq_options queue: :high_priority, retry: 10

    # sidekiq-cron appends the enqueue time once, so retries keep the original week.
    def perform(enqueued_at = nil)
      timestamp = enqueued_at ? Time.at(enqueued_at).utc : Time.current.utc
      Badges::AwardTag.call(enqueued_at: timestamp)
    end
  end
end
