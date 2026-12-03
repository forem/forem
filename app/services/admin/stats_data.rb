module Admin
  class StatsData
    HISTORICAL_CACHE_EXPIRY = 24.hours
    CACHE_RACE_CONDITION_TTL = 30.seconds
    TODAY_USER_CREATED_LOOKBACK = 1.hour

    def initialize(period = 7)
      @period = period
    end

    def call
      now = Time.current
      range_start = (now - @period.days).beginning_of_day
      today_start = now.beginning_of_day
      # `users` is indexed on `created_at` (not `registered_at`), so passing `range_start`
      # would re-scan up to 90 days of users on every refresh. A small lookback captures
      # accounts created just before UTC midnight that finish registering today.
      today_user_created_since = [today_start - TODAY_USER_CREATED_LOOKBACK, range_start].max

      historical_counts = fetch_historical_counts(range_start, today_start)
      today_counts = count_range(today_start..now, user_created_since: today_user_created_since)

      {
        published_posts: historical_counts[:published_posts] + today_counts[:published_posts],
        comments: historical_counts[:comments] + today_counts[:comments],
        public_reactions: historical_counts[:public_reactions] + today_counts[:public_reactions],
        new_users: historical_counts[:new_users] + today_counts[:new_users],
        period: @period
      }
    end

    private

    # Completed UTC days before today rarely change, so cache them per (period, date)
    # and only re-query today's partial day on short-TTL dashboard refreshes.
    def fetch_historical_counts(range_start, today_start)
      return zero_counts unless range_start < today_start

      cache_key = "admin/stats_data/historical/#{@period}/#{today_start.to_date.iso8601}"
      Rails.cache.fetch(
        cache_key,
        expires_in: HISTORICAL_CACHE_EXPIRY,
        race_condition_ttl: CACHE_RACE_CONDITION_TTL,
      ) do
        count_range(range_start...today_start, user_created_since: range_start)
      end
    end

    def count_range(time_range, user_created_since:)
      {
        published_posts: Article.where(published_at: time_range).count,
        comments: Comment.where(created_at: time_range).count,
        public_reactions: Reaction.public_category.where(created_at: time_range).count,
        new_users: User.where("created_at >= ?", user_created_since).where(registered_at: time_range).count
      }
    end

    def zero_counts
      { published_posts: 0, comments: 0, public_reactions: 0, new_users: 0 }
    end
  end
end
