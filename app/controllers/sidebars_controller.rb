class SidebarsController < ApplicationController
  ACTIVE_DISCUSSION_LIMIT = 8
  RECENTLY_VIEWED_ARTICLE_LIMIT = 30
  UPCOMING_EVENTS_LIMIT = 5
  ELEVATED_EVENTS_SIDEBAR_FLAG = :elevated_events_sidebar
  layout false

  def show
    if user_signed_in?
      get_active_discussions
      set_onboarding_checklist
      set_gems_to_give
    end
    get_upcoming_events if elevated_events_sidebar_enabled?
  end

  private

  def elevated_events_sidebar_enabled?
    if user_signed_in?
      FeatureFlag.enabled_for_user?(ELEVATED_EVENTS_SIDEBAR_FLAG, current_user) ||
        FeatureFlag.enabled?(ELEVATED_EVENTS_SIDEBAR_FLAG, current_user)
    else
      FeatureFlag.enabled?(ELEVATED_EVENTS_SIDEBAR_FLAG)
    end
  end

  def get_upcoming_events
    now = Time.current
    cached_events = Rails.cache.fetch("upcoming_elevated_events", expires_in: 5.minutes) do
      live_stream_priority = ActiveRecord::Base.sanitize_sql_array(
        [
          "CASE WHEN type_of = ? AND start_time <= ? AND primary_stream_url IS NOT NULL " \
          "AND primary_stream_url <> '' THEN 0 ELSE 1 END ASC",
          Event.type_ofs[:live_stream],
          now,
        ],
      )

      Event.published.elevated.includes(:page, :organization, :user)
        .where("end_time >= ?", now)
        .order(Arel.sql(live_stream_priority))
        .order(priority_elevation: :desc, start_time: :asc, id: :asc)
        .limit(UPCOMING_EVENTS_LIMIT + 1)
        .to_a
    end

    active_events = cached_events.select { |event| event.end_time.blank? || event.end_time >= now }
    embeddable_live_ids = active_events.each_with_object({}) do |event, map|
      if event.live_stream? && event.live?(now) && helpers.sidebar_event_stream_embed_url(event).present?
        map[event.id] = true
      end
    end
    active_events = active_events.sort_by do |event|
      [
        embeddable_live_ids[event.id] ? 0 : 1,
        event.priority_elevation? ? 0 : 1,
        event.start_time || Time.zone.at(0),
        event.id,
      ]
    end
    @featured_live_stream = active_events.detect { |event| embeddable_live_ids[event.id] }
    @has_more_upcoming_events = active_events.size > UPCOMING_EVENTS_LIMIT
    @upcoming_events = active_events.first(UPCOMING_EVENTS_LIMIT)
  end

  def get_active_discussions
    tag_names = current_user.cached_followed_tag_names
    languages = current_user.languages.pluck(:language)
    languages = [I18n.default_locale.to_s] if languages.empty?
    viewed_ids = recently_viewed_article_ids
    # Determined via field test
    order = Arel.sql("last_comment_at + (INTERVAL '1 minute' * LEAST(comment_score, 50)) DESC")

    base_scope = Article.published.from_subforem
      .where("published_at > ?", 1.week.ago)
      .with_at_least_home_feed_minimum_score

    relation = base_scope.featured
      .or(base_scope.where("comments_count >= ?", 15).where("comment_score >= ?", 25))
    if tag_names.present? || ENV["OPTIMIZED_TAGGABLE_QUERY"] != "true"
      relation = base_scope
        .where("comments_count > ?", 0)
        .cached_tagged_with_any(tag_names)
        .where(language: languages)
        .or(relation)
    end
    if viewed_ids.present?
      relation = relation.or(base_scope.where(id: viewed_ids).where("comments_count > ?", 1))
    end

    @active_discussions = relation
      .order(order)
      .limit(ACTIVE_DISCUSSION_LIMIT)
      .pluck(:path, :title, :comments_count, :created_at, :subforem_id)
  end

  def set_onboarding_checklist
    return unless Settings::General.display_sidebar_onboarding_checklist
    return if current_user.registered_at&.before?(28.days.ago)

    checklist = current_user.onboarding_checklist
    return unless checklist && !checklist.completed?

    @onboarding_checklist = checklist
  end

  # Members who aren't community leaders earn gems when their own content is
  # picked, so remind them they have some to pass on.
  def set_gems_to_give
    return unless FeatureFlag.enabled?(:community_favorites)
    return if current_user.community_leader? || current_user.unlimited_favorites?
    return unless current_user.earned_favorites_count.positive?

    @gems_to_give = current_user.earned_favorites_count
  end

  # UserActivity keeps the user's latest page views (newest first) as [article_id, created_at, seconds],
  # refreshed in the background after each page view. Reading it avoids querying page_views directly,
  # which has no (user_id, created_at) index and is slow for users with a long viewing history.
  def recently_viewed_article_ids
    UserActivity.where(user_id: current_user.id).pick(:recently_viewed_articles).to_a
      .first(RECENTLY_VIEWED_ARTICLE_LIMIT)
      .filter_map(&:first)
  end
end
