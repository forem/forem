module Admin
  class StatsData
    DAILY_CACHE_KEY_PREFIX = "admin/stats_data/daily/v1".freeze
    DAILY_CACHE_EXPIRY = 95.days
    RECENT_DAILY_CACHE_EXPIRY = 24.hours
    RECENT_DAYS_WINDOW = 2
    BACKFILL_CHUNK_DAYS = 14
    STAT_KEYS = %i[published_posts comments public_reactions new_users].freeze

    PUBLISHED_AT_DATE_SQL = Arel.sql("DATE(published_at)")
    CREATED_AT_DATE_SQL = Arel.sql("DATE(created_at)")

    def self.invalidate_day(timestamp)
      return if timestamp.blank?

      date = timestamp.respond_to?(:utc) ? timestamp.utc.to_date : timestamp.to_date
      Rails.cache.delete(daily_cache_key(date))
    end

    def self.daily_cache_key(date)
      "#{DAILY_CACHE_KEY_PREFIX}/#{date.iso8601}"
    end

    def initialize(period = 7)
      @period = period.to_i
    end

    def call
      now = Time.current.utc
      today = now.to_date
      today_start = utc_day_start(today)

      historical_counts = fetch_historical_counts(today)
      today_counts = count_range(today_start..now)

      STAT_KEYS.index_with { |key| historical_counts[key] + today_counts[key] }.merge(period: @period)
    end

    private

    # Completed UTC days rarely change, so cache each day individually across
    # the 7/30/90-day windows and backfill only missing days in bounded chunks.
    def fetch_historical_counts(today)
      dates = ((today - @period)...today).to_a
      return zero_counts if dates.empty?

      keys_by_date = dates.index_with { |date| self.class.daily_cache_key(date) }
      cached_by_key = Rails.cache.read_multi(*keys_by_date.values)

      daily_counts, missing_dates = partition_cached_days(keys_by_date, cached_by_key)
      backfill_missing_days(missing_dates, keys_by_date, daily_counts, today)

      sum_daily_counts(daily_counts.values)
    end

    def partition_cached_days(keys_by_date, cached_by_key)
      daily_counts = keys_by_date.each_with_object({}) do |(date, key), found|
        found[date] = cached_by_key[key] if cached_by_key[key]
      end
      [daily_counts, keys_by_date.keys - daily_counts.keys]
    end

    def backfill_missing_days(missing_dates, keys_by_date, daily_counts, today)
      contiguous_date_chunks(missing_dates).each do |chunk_dates|
        chunk_counts = count_days(chunk_dates)
        daily_counts.merge!(chunk_counts)
        write_chunk_to_cache(chunk_counts, keys_by_date, today)
      end
    end

    def write_chunk_to_cache(chunk_counts, keys_by_date, today)
      recent_cutoff = today - RECENT_DAYS_WINDOW
      chunk_counts.group_by { |date, _| date >= recent_cutoff ? RECENT_DAILY_CACHE_EXPIRY : DAILY_CACHE_EXPIRY }
        .each do |ttl, pairs|
          entries = pairs.to_h.transform_keys { |date| keys_by_date.fetch(date) }
          Rails.cache.write_multi(entries, expires_in: ttl)
        end
    end

    def contiguous_date_chunks(dates)
      return [] if dates.empty?

      dates.slice_when { |prev_date, next_date| next_date != prev_date + 1 }
        .flat_map { |run| run.each_slice(BACKFILL_CHUNK_DAYS).to_a }
    end

    def count_days(chunk_dates)
      chunk_range = utc_day_start(chunk_dates.first)...utc_day_start(chunk_dates.last + 1)
      return { chunk_dates.first => count_range(chunk_range) } if chunk_dates.size == 1

      posts_by_day = count_by_utc_day(Article.where(published_at: chunk_range), PUBLISHED_AT_DATE_SQL)
      comments_by_day = count_by_utc_day(Comment.where(created_at: chunk_range), CREATED_AT_DATE_SQL)
      reactions_by_day = count_by_utc_day(Reaction.public_category.where(created_at: chunk_range), CREATED_AT_DATE_SQL)
      users_by_day = count_registered_users_by_day(chunk_range)

      chunk_dates.index_with do |date|
        {
          published_posts: posts_by_day.fetch(date, 0),
          comments: comments_by_day.fetch(date, 0),
          public_reactions: reactions_by_day.fetch(date, 0),
          new_users: users_by_day.fetch(date, 0)
        }
      end
    end

    def count_range(time_range)
      {
        published_posts: Article.where(published_at: time_range).count,
        comments: Comment.where(created_at: time_range).count,
        public_reactions: Reaction.public_category.where(created_at: time_range).count,
        new_users: count_registered_users(time_range)
      }
    end

    # Count registered users via `created_at` (excluding `registered: false` via its partial index)
    # so PostgreSQL uses Index-Only Scans instead of heap-scanning unindexed `registered_at`.
    def count_registered_users(time_range)
      created_users = User.where(created_at: time_range).count
      return 0 unless created_users.positive?

      unregistered_users = User.where(registered: false, created_at: time_range).count
      [created_users - unregistered_users, 0].max
    end

    def count_registered_users_by_day(chunk_range)
      created_by_day = count_by_utc_day(User.where(created_at: chunk_range), CREATED_AT_DATE_SQL)
      return {} if created_by_day.empty?

      unregistered = count_by_utc_day(User.where(registered: false, created_at: chunk_range), CREATED_AT_DATE_SQL)
      created_by_day.to_h { |date, count| [date, [count - unregistered.fetch(date, 0), 0].max] }
    end

    def count_by_utc_day(relation, date_sql)
      relation.group(date_sql).count.transform_keys(&:to_date)
    end

    def sum_daily_counts(counts_list)
      STAT_KEYS.index_with { |key| counts_list.sum { |day_counts| day_counts[key].to_i } }
    end

    def utc_day_start(date)
      Time.utc(date.year, date.month, date.day)
    end

    def zero_counts
      STAT_KEYS.index_with(0)
    end
  end
end
