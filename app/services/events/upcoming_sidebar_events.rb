module Events
  class UpcomingSidebarEvents
    FEATURE_FLAG = :elevated_events_sidebar
    CACHE_KEY = "upcoming_elevated_events".freeze
    CACHE_TTL = 5.minutes
    LIMIT = 5

    Result = Data.define(:events, :featured_live_stream, :has_more)

    def self.enabled_for?(user: nil)
      if user.present?
        FeatureFlag.enabled_for_user?(FEATURE_FLAG, user) ||
          FeatureFlag.enabled?(FEATURE_FLAG, user)
      else
        FeatureFlag.enabled?(FEATURE_FLAG)
      end
    end

    def self.call(now: Time.current, stream_embed_checker: nil)
      new(now: now, stream_embed_checker: stream_embed_checker).call
    end

    def initialize(now: Time.current, stream_embed_checker: nil)
      @now = now
      @stream_embed_checker = stream_embed_checker
    end

    def call
      cached_events = fetch_cached_events
      active_events = cached_events.select { |event| event.end_time.blank? || event.end_time >= @now }
      embeddable_live_ids = collect_embeddable_live_ids(active_events)

      ranked_events = active_events.sort_by do |event|
        [
          embeddable_live_ids[event.id] ? 0 : 1,
          event.priority_elevation? ? 0 : 1,
          start_time_for(event),
          event.id,
        ]
      end
      featured_live_stream = ranked_events.detect { |event| embeddable_live_ids[event.id] }

      Result.new(
        events: chronological(ranked_events.first(LIMIT), featured_live_stream),
        featured_live_stream: featured_live_stream,
        has_more: ranked_events.size > LIMIT,
      )
    end

    private

    def chronological(events, featured_live_stream)
      events.sort_by do |event|
        [event == featured_live_stream ? 0 : 1, start_time_for(event), event.id]
      end
    end

    def start_time_for(event)
      event.start_time || Time.zone.at(0)
    end

    def fetch_cached_events
      Rails.cache.fetch(CACHE_KEY, expires_in: CACHE_TTL) do
        live_stream_priority = ActiveRecord::Base.sanitize_sql_array(
          [
            "CASE WHEN type_of = ? AND start_time <= ? AND primary_stream_url IS NOT NULL " \
            "AND primary_stream_url <> '' THEN 0 ELSE 1 END ASC",
            Event.type_ofs[:live_stream],
            @now,
          ],
        )

        Event.published.elevated.includes(:page, :organization, :user)
          .where("end_time >= ?", @now)
          .order(Arel.sql(live_stream_priority))
          .order(priority_elevation: :desc, start_time: :asc, id: :asc)
          .limit(LIMIT + 1)
          .to_a
      end
    end

    def collect_embeddable_live_ids(events)
      events.each_with_object({}) do |event, map|
        next unless event.live_stream? && event.live?(@now)
        next unless embeddable_stream?(event)

        map[event.id] = true
      end
    end

    def embeddable_stream?(event)
      if @stream_embed_checker
        @stream_embed_checker.call(event)
      else
        event.primary_stream_url.present?
      end
    end
  end
end
