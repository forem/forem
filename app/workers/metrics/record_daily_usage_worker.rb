module Metrics
  class RecordDailyUsageWorker
    include Sidekiq::Job
    sidekiq_options queue: :low_priority, retry: 10

    def perform
      # Articles published in the past 24 hours with at least 15 "score" (positive/negative reactions)
      articles_min_15_score_past_24h = Article.published.from_subforem.where("score >= ? AND published_at > ?", 15, 1.day.ago).size
      ForemStatsClient.count(
        "articles.min_15_score_past_24h",
        articles_min_15_score_past_24h,
        tags: ["resource:articles"],
      )

      # Articles published in the past 24 hours with at least 15 "score" (positive/negative reactions)
      articles_min_15_comment_score_past_24h = Article.published.from_subforem
        .where("comment_score >= ? AND published_at > ?", 15, 1.day.ago)
        .size
      ForemStatsClient.count(
        "articles.min_15_comment_score_past_24h",
        articles_min_15_comment_score_past_24h,
        tags: ["resource:articles"],
      )

      # Articles published in the past 24 which were that user's first article
      first_articles_past_24h = Article.where(nth_published_by_author: 1).where("published_at > ?", 1.day.ago).size
      ForemStatsClient.count("articles.first_past_24h", first_articles_past_24h, tags: ["resource:articles"])

      # Users who signed up in the past 24 hours who have made at least 1 comment so far
      new_users_min_1_comment_past_24h = User.where("comments_count >= ? AND registered_at > ?", 1, 24.hours.ago).size
      ForemStatsClient.count(
        "users.new_min_1_comment_past_24h",
        new_users_min_1_comment_past_24h,
        tags: ["resource:users"],
      )

      # Total negative reactions in the past 24 hours
      negative_reactions_past_24h = Reaction.where("points < 0").where("created_at > ?", 1.day.ago).size
      ForemStatsClient.count("reactions.negative_past_24h", negative_reactions_past_24h, tags: ["resource:reactions"])

      # Total abuse (etc.) reports in the past 24 hours
      categories = ["spam", "other", "rude or vulgar", "harassment"]
      reports_past_24_hours = FeedbackMessage.where(category: categories).where("created_at > ?", 1.day.ago).size
      ForemStatsClient.count(
        "feedback_messages.reports_past_24_hours",
        reports_past_24_hours,
        tags: ["resource:feedback_messages"],
      )

      # Counts of total days active (1-7) in the past week,
      # e.g. 5000 users visited once this week, 3500 visited twice, etc.
      get_days_active_past_week_counts
    end

    private

    ACTIVE_DAYS_PAST_WEEK_SQL = <<~SQL.squish.freeze
      WITH active_days_per_user AS (
        SELECT
          page_views.user_id,
          COUNT(
            DISTINCT FLOOR(EXTRACT(EPOCH FROM (?::timestamp - page_views.created_at)) / 86400.0)::integer
          ) AS day_count
        FROM page_views
        WHERE page_views.created_at > ?
          AND page_views.created_at < ?
          AND page_views.user_id IS NOT NULL
        GROUP BY page_views.user_id
      )
      SELECT
        active_days_per_user.day_count,
        COUNT(*) AS established_count,
        COUNT(*) FILTER (WHERE users.registered_at > ?) AS new_count
      FROM active_days_per_user
      INNER JOIN users ON users.id = active_days_per_user.user_id
      WHERE users.registered_at < ?
      GROUP BY active_days_per_user.day_count
    SQL
    private_constant :ACTIVE_DAYS_PAST_WEEK_SQL

    def get_days_active_past_week_counts
      now = Time.current.utc
      window_start = now - 7.days
      new_user_cutoff = now - 8.days

      sql = ActiveRecord::Base.sanitize_sql_array(
        [ACTIVE_DAYS_PAST_WEEK_SQL, now, window_start, now, new_user_cutoff, window_start],
      )

      ActiveRecord::Base.connection.select_rows(sql).each do |day_count, established_count, new_count|
        record_active_days_metric("established", day_count.to_i, established_count.to_i)
        record_active_days_metric("new", day_count.to_i, new_count.to_i)
      end
    end

    def record_active_days_metric(group, day_count, user_count)
      return unless user_count.positive?

      ForemStatsClient.count(
        "users.active_days_past_week",
        user_count,
        tags: ["resource:users", "group:#{group}", "day_count:#{day_count}"],
      )
    end
  end
end
