class FeedConfig < ApplicationRecord
  LOW_IMPRESSION_COUNT = 25
  TOP_POOL_LIMIT = 15
  FULL_CREDIT_REPEAT_VISITS = 2
  REPEAT_VISIT_SCORE_MULTIPLIER = 1.0
  POWER_USER_REPEAT_VISIT_SCORE_MULTIPLIER = 1.5

  BUCKET_ALL = "all".freeze
  BUCKET_FEED_NEW_USER = "feed_new_user".freeze
  BUCKET_FEED_CASUAL_USER = "feed_casual_user".freeze
  BUCKET_FEED_ACTIVE_USER = "feed_active_user".freeze
  BUCKET_FEED_POWER_USER = "feed_power_user".freeze
  BUCKET_DIGEST = "digest".freeze

  FEED_TARGETING_BUCKETS = [
    BUCKET_FEED_NEW_USER,
    BUCKET_FEED_CASUAL_USER,
    BUCKET_FEED_ACTIVE_USER,
    BUCKET_FEED_POWER_USER,
  ].freeze

  NON_ALL_TARGETING_BUCKETS = (FEED_TARGETING_BUCKETS + [BUCKET_DIGEST]).freeze
  TARGETING_BUCKETS = ([BUCKET_ALL] + NON_ALL_TARGETING_BUCKETS).freeze

  enum :targeting_bucket, {
    all: 0,
    feed_new_user: 1,
    feed_casual_user: 2,
    feed_active_user: 3,
    feed_power_user: 4,
    digest: 5
  }, prefix: :bucket, validate: true

  POWER_USER_MIN_COMMENT_DAYS = 4
  ACTIVE_USER_MIN_PAGEVIEW_DAYS = 3
  ACTIVITY_LOOKBACK = 7.days

  DEFAULT_SEMANTIC_CANDIDATE_LIMIT = 200
  MIN_SEMANTIC_CANDIDATE_LIMIT = 100
  MAX_SEMANTIC_CANDIDATE_LIMIT = 1000

  DEFAULT_FEED_LOOKBACK_DAYS = 10
  MIN_FEED_LOOKBACK_HOURS = 1

  has_many :feed_events, dependent: :nullify

  validates :targeting_bucket, inclusion: { in: TARGETING_BUCKETS }, presence: true
  validates :semantic_candidate_limit,
            numericality: {
              only_integer: true,
              greater_than_or_equal_to: MIN_SEMANTIC_CANDIDATE_LIMIT,
              less_than_or_equal_to: MAX_SEMANTIC_CANDIDATE_LIMIT
            }
  validates :feed_lookback_hours,
            numericality: {
              only_integer: true,
              greater_than_or_equal_to: 0
            }
  validates :published_at_diversity_weight, numericality: { greater_than_or_equal_to: 0 }

  ARCHIVE_TOP_LIMIT = 1000
  ARCHIVE_AGE_THRESHOLD = 2.days
  ADMIN_DASHBOARD_SUMMARY_VERSION_CACHE_KEY = "admin/feed_configs/dashboard_summary/version/v1".freeze

  after_commit :expire_admin_dashboard_summary_cache, on: %i[create destroy]
  after_update_commit :expire_admin_dashboard_summary_cache_on_bucket_or_status_change

  scope :active, -> { where(archived: false) }
  scope :archived, -> { where(archived: true) }
  scope :for_targeting_bucket, ->(bucket) { where(targeting_bucket: bucket) }

  def self.targeting_bucket_for(user = nil, context_type: nil)
    return BUCKET_DIGEST if context_type.to_s.in?([FeedEvent::CONTEXT_TYPE_EMAIL, BUCKET_DIGEST])
    return BUCKET_FEED_CASUAL_USER unless user

    if power_user?(user)
      BUCKET_FEED_POWER_USER
    elsif active_user?(user)
      BUCKET_FEED_ACTIVE_USER
    elsif new_user?(user)
      BUCKET_FEED_NEW_USER
    else
      BUCKET_FEED_CASUAL_USER
    end
  end

  def self.power_user?(user)
    return false unless user&.id

    cutoff = ACTIVITY_LOOKBACK.ago
    if user.respond_to?(:last_comment_at) && user.last_comment_at.present? && user.last_comment_at < cutoff
      return false
    end

    Comment.where(user_id: user.id)
      .where("created_at >= ?", cutoff)
      .distinct
      .count(Arel.sql("DATE(created_at)")) >= POWER_USER_MIN_COMMENT_DAYS
  end

  def self.active_user?(user)
    return false unless user&.id && user.respond_to?(:user_activity)

    recent_views = user.user_activity&.recently_viewed_articles
    return false if recent_views.blank?

    now = Time.current
    activity_days = if Time.zone&.tzinfo&.name == "Etc/UTC"
                      ForemNative.activity_distinct_days_since(recent_views, now.tv_sec - (7 * 86_400), now.tv_nsec)
                    else
                      ForemNative.activity_distinct_days_since(recent_views, ACTIVITY_LOOKBACK.ago)
                    end
    activity_days ||= legacy_active_user_days(recent_views)

    activity_days >= ACTIVE_USER_MIN_PAGEVIEW_DAYS
  end

  def self.legacy_active_user_days(recent_views, cutoff = ACTIVITY_LOOKBACK.ago)
    recent_views.filter_map do |entry|
      timestamp = entry.is_a?(Array) ? entry[1] : nil
      next unless timestamp

      dt = timestamp.to_datetime
      dt.to_date if dt >= cutoff
    rescue StandardError
      nil
    end.uniq.size
  end
  private_class_method :legacy_active_user_days

  def self.new_user?(user)
    return false unless user

    signup_time = (user.respond_to?(:registered_at) && user.registered_at) ||
      (user.respond_to?(:created_at) && user.created_at)
    signup_time.present? && signup_time >= ACTIVITY_LOOKBACK.ago
  end

  def self.archive_stale_configs!
    cutoff = ARCHIVE_AGE_THRESHOLD.ago
    archived_any = false
    TARGETING_BUCKETS.each do |bucket|
      bucket_scope = active.where(targeting_bucket: bucket)
      top_ids = bucket_scope
        .order(feed_success_score: :desc, id: :desc)
        .limit(ARCHIVE_TOP_LIMIT)
        .ids

      stale_configs = bucket_scope
        .where("created_at < ?", cutoff)
        .where.not(id: top_ids)
        .where(
          "NOT EXISTS (SELECT 1 FROM feed_config_assignments " \
          "WHERE feed_config_id = feed_configs.id AND expires_at > ?)", Time.current
        )
      stale_configs.in_batches(of: 1000) do |batch|
        transaction do
          # Selection holds this same lock until its assignment commits. The
          # subsequent UPDATE gets a fresh snapshot of those assignments.
          locked_ids = batch.reorder(:id).lock.ids
          updated = stale_configs.where(id: locked_ids).update_all(archived: true, updated_at: Time.current)
          archived_any = true if updated.positive?
        end
      end
    end
  ensure
    expire_admin_dashboard_summary_cache if archived_any
  end

  def self.expire_admin_dashboard_summary_cache
    Rails.cache.write(ADMIN_DASHBOARD_SUMMARY_VERSION_CACHE_KEY, SecureRandom.hex(8))
  end

  def self.select_for_feed(preferred_id: nil, user: nil, context_type: nil, targeting_bucket: nil)
    if preferred_id.present?
      preferred = active.find_by(id: preferred_id)
      return preferred if preferred
    end

    bucket = resolve_selection_bucket(user: user, context_type: context_type, targeting_bucket: targeting_bucket)
    if bucket.present? && bucket != BUCKET_ALL
      select_for_targeted_bucket(bucket)
    else
      select_from_scope(active)
    end
  end

  def self.max_feed_lookback_hours
    subforem_id = RequestStore.store[:subforem_id] || RequestStore.store[:default_subforem_id] ||
      Subforem.cached_default_id
    lookback_days = Settings::UserExperience.feed_lookback_days(subforem_id: subforem_id).to_i
    days = lookback_days.positive? ? lookback_days : DEFAULT_FEED_LOOKBACK_DAYS
    days * 24
  end

  def self.repeat_visit_score_multiplier_sql
    power_user_bucket = targeting_buckets.fetch(BUCKET_FEED_POWER_USER)
    "CASE WHEN targeting_bucket = #{power_user_bucket} " \
      "THEN #{POWER_USER_REPEAT_VISIT_SCORE_MULTIPLIER} " \
      "ELSE #{REPEAT_VISIT_SCORE_MULTIPLIER} END"
  end

  def self.record_repeat_visit(config_id, repeat_number: 1)
    credit = if repeat_number > FULL_CREDIT_REPEAT_VISITS && FeatureFlag.enabled?(:taper_feed_config_repeat_visits)
               FULL_CREDIT_REPEAT_VISITS.fdiv(repeat_number)
             else
               1.0
             end

    # Use the last measured impression-user denominator, just as the engagement
    # score does. Normal feedback refreshes reconcile it with any new viewers.
    # Both score refreshes and this increment read the counter inside UPDATE so
    # concurrent engagement feedback cannot overwrite newly earned return credit.
    where(id: config_id, archived: false).update_all(
      "feed_repeat_visits_count = feed_repeat_visits_count + 1, " \
      "feed_repeat_visit_discount = feed_repeat_visit_discount + #{1.0 - credit}, " \
      "feed_success_score = COALESCE(feed_success_score, 0) + " \
      "CASE WHEN feed_impression_users_count > 0 " \
      "THEN #{credit} * (#{repeat_visit_score_multiplier_sql}) / feed_impression_users_count ELSE 0 END",
    )
  end

  def self.resolve_selection_bucket(user: nil, context_type: nil, targeting_bucket: nil)
    if targeting_bucket.present? && TARGETING_BUCKETS.include?(targeting_bucket.to_s)
      targeting_bucket.to_s
    elsif user.present? || context_type.present?
      targeting_bucket_for(user, context_type: context_type)
    end
  end
  private_class_method :resolve_selection_bucket

  def self.select_from_scope(scope)
    roll = rand(100)
    selected = if roll < 20 # 20% of the time, prioritize the newest low-impression configs
                 scope
                   .where("feed_impressions_count < ?", LOW_IMPRESSION_COUNT)
                   .order(created_at: :desc)
                   .limit(TOP_POOL_LIMIT)
                   .sample
               elsif roll < 25 # 5% of the time, pick a random config so none are completely starved
                 scope.order("RANDOM()").limit(1).first
               end

    proven_pool = scope.where("feed_impressions_count >= ?", LOW_IMPRESSION_COUNT)
    tested_pool = scope.where("feed_impressions_count > 0")

    selected ||
      proven_pool.order(feed_success_score: :desc).limit(rand(1..TOP_POOL_LIMIT)).sample ||
      tested_pool.order(feed_success_score: :desc).limit(rand(1..TOP_POOL_LIMIT)).sample ||
      scope.order(feed_success_score: :desc).limit(rand(1..TOP_POOL_LIMIT)).sample ||
      scope.first_or_create
  end
  private_class_method :select_from_scope

  def self.select_for_targeted_bucket(bucket)
    bucket_scope = active.where(targeting_bucket: bucket)
    # `fallback_scope` only includes `[bucket, BUCKET_ALL]` where `BUCKET_ALL` is 0
    # and every targeted bucket enum value is > 0, so `targeting_bucket: :desc`
    # orders the target bucket ahead of `BUCKET_ALL` while matching the B-tree index.
    fallback_scope = active.where(targeting_bucket: [bucket, BUCKET_ALL])

    roll = rand(100)
    selected = if roll < 20 # 20% of the time, prioritize the newest low-impression configs in this bucket
                 low_imp_candidates = fallback_scope
                   .where("feed_impressions_count < ?", LOW_IMPRESSION_COUNT)
                   .order(targeting_bucket: :desc, created_at: :desc)
                   .limit(TOP_POOL_LIMIT)
                   .to_a
                 bucket_candidates = low_imp_candidates.select { |c| c.targeting_bucket == bucket.to_s }
                 (bucket_candidates.presence || low_imp_candidates).sample
               elsif roll < 25 # 5% of the time, pick a random config so none are completely starved
                 fallback_scope.order(targeting_bucket: :desc).order(Arel.sql("RANDOM()")).limit(1).first
               end

    proven_fallback = fallback_scope.where("feed_impressions_count >= ?", LOW_IMPRESSION_COUNT)
    tested_fallback = fallback_scope.where("feed_impressions_count > 0")

    selected ||
      proven_fallback.order(targeting_bucket: :desc, feed_success_score: :desc).limit(rand(1..TOP_POOL_LIMIT)).sample ||
      tested_fallback.order(targeting_bucket: :desc, feed_success_score: :desc).limit(rand(1..TOP_POOL_LIMIT)).sample ||
      fallback_scope.order(targeting_bucket: :desc, feed_success_score: :desc).limit(rand(1..TOP_POOL_LIMIT)).sample ||
      bucket_scope.first_or_create
  end
  private_class_method :select_for_targeted_bucket

  def repeat_visit_score_multiplier
    if bucket_feed_power_user?
      POWER_USER_REPEAT_VISIT_SCORE_MULTIPLIER
    else
      REPEAT_VISIT_SCORE_MULTIPLIER
    end
  end

  def score_sql(user, include_semantic: true)
    ForemNative.feed_config_score_sql(*native_score_sql_payload(user, include_semantic: include_semantic)) ||
      legacy_score_sql(user, include_semantic: include_semantic)
  end

  def base_score_sql(user)
    ForemNative.feed_config_score_sql(*native_score_sql_payload(user, include_semantic: false)) ||
      legacy_score_sql(user, include_semantic: false)
  end

  # A blank admin form field would cast to nil; treat it as "disabled" rather than
  # failing validation or hitting the NOT NULL constraint on save.
  def published_at_diversity_weight=(value)
    super(value.presence || 0.0)
  end

  def semantic_similarity_active?(user)
    return false unless semantic_similarity_weight.positive? && user.respond_to?(:user_activity)

    activity_store = user.user_activity
    activity_store.respond_to?(:interest_embedding) && activity_store.interest_embedding.present?
  end

  def effective_semantic_candidate_limit
    (semantic_candidate_limit.presence || DEFAULT_SEMANTIC_CANDIDATE_LIMIT)
      .to_i
      .clamp(MIN_SEMANTIC_CANDIDATE_LIMIT, MAX_SEMANTIC_CANDIDATE_LIMIT)
  end

  def effective_feed_lookback_hours(max_hours: self.class.max_feed_lookback_hours)
    hours = feed_lookback_hours.to_i
    return max_hours unless hours.positive?

    hours.clamp(MIN_FEED_LOOKBACK_HOURS, [max_hours, MIN_FEED_LOOKBACK_HOURS].max)
  end

  # Midpoint (in hours) of the effective candidate window. The
  # `published_at_diversity_weight` SQL term is a U-shaped curve centred here, so
  # it honours the per-config `feed_lookback_hours` (and the
  # DEFAULT_FEED_LOOKBACK_DAYS fallback) exactly like the candidate query does.
  def published_at_diversity_half_lookback_hours
    effective_feed_lookback_hours / 2.0
  end

  def semantic_similarity_sql(user)
    return "0" unless semantic_similarity_active?(user)

    embedding_values = user.user_activity.interest_embedding.to_a
    embedding_literal = "[#{embedding_values.join(',')}]"
    embedding_sql = self.class.connection.quote(embedding_literal)
    semantic_similarity_published_since = self.class.connection.quote(30.days.ago.utc.to_fs(:db))

    <<~SQL.squish
      (
        CASE
          WHEN articles.semantic_embedding IS NOT NULL
            AND articles.published_at >= #{semantic_similarity_published_since}
          THEN (1 - (articles.semantic_embedding <=> #{embedding_sql})) * #{semantic_similarity_weight}
          ELSE 0
        END
      )
    SQL
  end

  def create_slightly_modified_clone!(user: nil, context_type: nil, targeting_bucket: nil)
    clone = dup
    clone.comment_recency_weight = comment_recency_weight * rand(0.9..1.1)
    clone.comment_score_weight = comment_score_weight * rand(0.9..1.1)
    clone.feed_success_weight = feed_success_weight * rand(0.9..1.1)
    clone.label_match_weight = label_match_weight * rand(0.9..1.1)
    clone.semantic_similarity_weight = semantic_similarity_weight * rand(0.9..1.1)
    if semantic_similarity_weight.positive?
      clone.semantic_candidate_limit = (effective_semantic_candidate_limit * rand(0.9..1.1))
        .round
        .clamp(MIN_SEMANTIC_CANDIDATE_LIMIT, MAX_SEMANTIC_CANDIDATE_LIMIT)
    end
    if feed_lookback_hours.to_i.positive?
      max_hours = [self.class.max_feed_lookback_hours, MIN_FEED_LOOKBACK_HOURS].max
      clone.feed_lookback_hours = (effective_feed_lookback_hours(max_hours: max_hours) * rand(0.9..1.1))
        .round
        .clamp(MIN_FEED_LOOKBACK_HOURS, max_hours)
    end
    clone.lookback_window_weight = lookback_window_weight * rand(0.9..1.1)
    clone.organization_follow_weight = organization_follow_weight * rand(0.9..1.1)
    clone.precomputed_selections_weight = precomputed_selections_weight * rand(0.9..1.1)
    clone.recency_weight = recency_weight * rand(0.9..1.1)
    clone.published_at_diversity_weight = published_at_diversity_weight * rand(0.9..1.1)
    clone.score_weight = score_weight * rand(0.9..1.1)
    clone.tag_follow_weight = tag_follow_weight * rand(0.9..1.1)
    clone.user_follow_weight = user_follow_weight * rand(0.9..1.1)
    clone.randomness_weight = randomness_weight * rand(0.9..1.1)
    clone.recent_article_suppression_rate = recent_article_suppression_rate * rand(0.9..1.1)
    clone.published_today_weight = published_today_weight * rand(0.9..1.1)
    clone.general_past_day_bonus_weight = general_past_day_bonus_weight * rand(0.9..1.1)
    clone.recently_active_past_day_bonus_weight = recently_active_past_day_bonus_weight * rand(0.9..1.1)
    clone.featured_weight = featured_weight * rand(0.9..1.1)
    clone.favorited_weight = favorited_weight * rand(0.9..1.1)
    clone.status_weight = status_weight * rand(0.9..1.1)
    clone.follow_status_weight = follow_status_weight * rand(0.9..1.1)
    clone.clickbait_score_weight = clickbait_score_weight * rand(0.9..1.1)
    clone.compellingness_score_weight = compellingness_score_weight * rand(0.9..1.1)
    clone.language_match_weight = language_match_weight * rand(0.9..1.1)
    clone.recent_subforem_weight = recent_subforem_weight * rand(0.9..1.1)
    clone.subforem_follow_weight = subforem_follow_weight * rand(0.9..1.1)
    clone.recent_page_views_shuffle_weight = recent_page_views_shuffle_weight * rand(0.9..1.1)
    clone.ai_disclosure_matching_weight = ai_disclosure_matching_weight * rand(0.9..1.1)
    clone.autonomous_ai_penalty_weight = autonomous_ai_penalty_weight * rand(0.9..1.1)
    clone.recent_tag_count_min = [recent_tag_count_min + rand(-1..1), 0].max if recent_tag_count_min.positive?
    clone.recent_tag_count_max = [recent_tag_count_max + rand(-1..1), 12].min if recent_tag_count_max.positive?
    clone.recent_tag_count_max = clone.recent_tag_count_min if clone.recent_tag_count_max < clone.recent_tag_count_min
    clone.all_time_tag_count_min = [all_time_tag_count_min + rand(-1..1), 0].max if all_time_tag_count_min.positive?
    clone.all_time_tag_count_max = [all_time_tag_count_max + rand(-1..1), 12].min if all_time_tag_count_max.positive?
    if clone.all_time_tag_count_max < clone.all_time_tag_count_min
      clone.all_time_tag_count_max = clone.all_time_tag_count_min
    end
    clone.targeting_bucket = cloned_targeting_bucket(
      user: user,
      context_type: context_type,
      requested_bucket: targeting_bucket,
    )
    clone.feed_impressions_count = 0
    clone.feed_impression_users_count = 0
    clone.feed_repeat_visits_count = 0
    clone.feed_repeat_visit_discount = 0.0
    clone.feed_success_score = 0.0
    clone.archived = false
    clone.tap(&:save)
  end

  private

  def expire_admin_dashboard_summary_cache
    self.class.expire_admin_dashboard_summary_cache
  end

  def expire_admin_dashboard_summary_cache_on_bucket_or_status_change
    return unless saved_change_to_archived? || saved_change_to_targeting_bucket?

    self.class.expire_admin_dashboard_summary_cache
  end

  def resolve_user_languages(user)
    languages = if user.respond_to?(:cached_languages)
                  user.cached_languages
                elsif user.respond_to?(:languages) && user.languages.respond_to?(:loaded?) && user.languages.loaded?
                  user.languages.map(&:language)
                elsif user.respond_to?(:languages)
                  user.languages.pluck(:language)
                else
                  []
                end
    languages.presence || [I18n.default_locale.to_s]
  end

  def resolve_relevant_tag_names(user, activity_store)
    if recent_tag_count_min.positive? && recent_tag_count_max.positive?
      recent_tags_count = rand(recent_tag_count_min..recent_tag_count_max)
    end
    if all_time_tag_count_min.positive? && all_time_tag_count_max.positive?
      all_time_tags_count = rand(all_time_tag_count_min..all_time_tag_count_max)
    end
    activity_store&.relevant_tags(recent_tags_count || 5, all_time_tags_count || 5) ||
      user.cached_followed_tag_names
  end

  def resolve_ai_preference_code(user)
    return 0 unless ai_disclosure_matching_weight.positive?

    user_setting = user.respond_to?(:setting) ? user.setting : nil
    if user_setting&.minimize_ai_feed_ai?
      1
    elsif user_setting&.hide_fully_autonomous_feed_ai?
      2
    else
      0
    end
  end

  def native_score_sql_payload(user, include_semantic: true) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
    activity_store = user.user_activity
    tag_names = resolve_relevant_tag_names(user, activity_store)

    optimized_tags_query = ENV["OPTIMIZED_FEED_TAGS_QUERY"] == "true"
    optimized_tags_limit = if tag_follow_weight.positive? && tag_names.present? && optimized_tags_query
                             rand(20..40)
                           else
                             24
                           end

    store = RequestStore.store
    is_root_subforem = !Subforem.disabled_by_env? &&
      store[:subforem_id].present? &&
      store[:root_subforem_id].present? &&
      store[:subforem_id] == store[:root_subforem_id]

    alltime_users = activity_store&.alltime_users
    needs_user_follows = user_follow_weight.positive? || follow_status_weight.positive?
    alltime_users_source = alltime_users || (needs_user_follows ? user.cached_following_users_ids : nil)
    alltime_users_cap = alltime_users ? 200 : 0

    alltime_orgs = activity_store&.alltime_organizations
    needs_org_follows = organization_follow_weight.positive?
    alltime_orgs_source = alltime_orgs || (needs_org_follows ? user.cached_following_organizations_ids : nil)
    alltime_orgs_cap = alltime_orgs ? 200 : 0

    precomputed_selections = if precomputed_selections_weight.positive?
                               RecommendedArticlesList
                                 .where(user_id: user.id)
                                 .where("expires_at > ?", Time.current)
                                 .last&.article_ids
                             end

    effective_semantic_weight = include_semantic ? semantic_similarity_weight : 0.0
    interest_embedding = if effective_semantic_weight.positive? &&
        activity_store.respond_to?(:interest_embedding) &&
        activity_store.interest_embedding.present?
                           activity_store.interest_embedding.to_a
                         end

    ai_pref_code = resolve_ai_preference_code(user)
    languages = resolve_user_languages(user) if language_match_weight.positive? && score_weight.positive?
    random_seed = randomness_weight.positive? ? rand(10_000) : 0
    now = Time.current
    now_sec = now.tv_sec
    now_nanos = now.tv_nsec
    utc_zone = Time.zone&.tzinfo&.name == "Etc/UTC"
    missing_second_view = activity_store&.recently_viewed_articles&.second.nil?
    default_second_sec = if !utc_zone && lookback_window_weight.positive? && missing_second_view
                           4.days.ago.tv_sec
                         else
                           now_sec - (4 * 86_400)
                         end
    cutoff_30d_sec = !utc_zone && effective_semantic_weight.positive? ? 30.days.ago.tv_sec : now_sec - (30 * 86_400)

    weights = [
      feed_success_weight,
      comment_score_weight,
      score_weight,
      organization_follow_weight,
      user_follow_weight,
      follow_status_weight,
      tag_follow_weight,
      subforem_follow_weight,
      label_match_weight,
      recency_weight,
      comment_recency_weight,
      lookback_window_weight,
      precomputed_selections_weight,
      recent_article_suppression_rate,
      published_today_weight,
      general_past_day_bonus_weight,
      recently_active_past_day_bonus_weight,
      recent_subforem_weight,
      effective_semantic_weight,
      ai_disclosure_matching_weight,
      autonomous_ai_penalty_weight,
      featured_weight,
      favorited_weight,
      status_weight,
      clickbait_score_weight,
      compellingness_score_weight,
      language_match_weight,
      randomness_weight,
      published_at_diversity_weight,
    ]

    context = [
      !activity_store.nil?,
      activity_store&.recently_viewed_articles,
      alltime_users_source,
      alltime_users_cap,
      activity_store&.recent_users,
      alltime_orgs_source,
      alltime_orgs_cap,
      activity_store&.recent_organizations,
      activity_store&.alltime_subforems,
      tag_names,
      optimized_tags_query,
      optimized_tags_limit,
      is_root_subforem,
      activity_store&.recent_labels,
      precomputed_selections,
      activity_store&.recent_subforems,
      interest_embedding,
      ai_pref_code,
      languages,
      random_seed,
      now_sec - 86_400,
      now_nanos,
      default_second_sec,
      cutoff_30d_sec,
      published_at_diversity_weight.positive? ? published_at_diversity_half_lookback_hours : 0.0,
    ]

    [weights, context]
  end

  def legacy_score_sql(user, include_semantic: true) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
    activity_store = user.user_activity

    recent_pageviews_count = activity_store&.recently_viewed_articles&.count do |_, timestamp|
      timestamp.to_datetime > 24.hours.ago
    end || 0
    user_follow_ids = (activity_store&.alltime_users&.first(200) || user.cached_following_users_ids) +
      (activity_store&.recent_users&.compact || [])
    base_org_ids = activity_store&.alltime_organizations&.first(200) || user.cached_following_organizations_ids
    organization_follow_ids = base_org_ids + (activity_store&.recent_organizations&.compact || [])
    subforem_follow_ids = activity_store&.alltime_subforems || []
    tag_names = resolve_relevant_tag_names(user, activity_store)
    label_names = activity_store&.recent_labels || []

    activity_tracked_pageview_time = activity_store&.recently_viewed_articles&.second
    time_of_second_latest_page_view = if activity_tracked_pageview_time
                                        activity_tracked_pageview_time[1].to_datetime
                                      else
                                        4.days.ago
                                      end
    lookback_window = time_of_second_latest_page_view - 18.hours

    terms = []

    terms << "(articles.feed_success_score * #{feed_success_weight})" if feed_success_weight.positive?
    terms << "(articles.comment_score * #{comment_score_weight})" if comment_score_weight.positive?
    terms << "(articles.score * #{score_weight})" if score_weight.positive?

    if organization_follow_weight.positive?
      org_ids = organization_follow_ids.compact_blank
      org_ids_str = org_ids.empty? ? "-1" : org_ids.join(",")
      terms << "(CASE WHEN articles.organization_id IN (#{org_ids_str}) THEN #{organization_follow_weight} ELSE 0 END)"
    end

    if user_follow_weight.positive?
      user_ids = user_follow_ids.compact_blank
      user_ids_str = user_ids.empty? ? "-1" : user_ids.join(",")
      terms << "(CASE WHEN articles.user_id IN (#{user_ids_str}) THEN #{user_follow_weight} ELSE 0 END)"
    end

    if follow_status_weight.positive?
      user_ids = user_follow_ids.compact_blank
      user_ids_str = user_ids.empty? ? "-1" : user_ids.join(",")
      terms << "(CASE WHEN articles.type_of = 1 AND articles.user_id IN (#{user_ids_str}) " \
               "THEN #{follow_status_weight} ELSE 0 END)"
    end

    if tag_follow_weight.positive? && tag_names.present?
      tag_condition = if ENV["OPTIMIZED_FEED_TAGS_QUERY"] == "true"
                        tags_overlap_sql = tag_names.first(rand(20..40)).map do |t|
                          self.class.connection.quote(t)
                        end.join(",")
                        "CASE WHEN articles.tags_array && ARRAY[#{tags_overlap_sql}]::text[] " \
                          "THEN #{tag_follow_weight} ELSE 0 END"
                      else
                        clauses = tag_names.first(24).map do |tag|
                          "articles.cached_tag_list ~ '[[:<:]]#{tag}[[:>:]]'"
                        end.join(" OR ")
                        "CASE WHEN #{clauses} THEN #{tag_follow_weight} ELSE 0 END"
                      end
      terms << "(#{tag_condition})"
    end

    if subforem_follow_weight.positive? &&
        !Subforem.disabled_by_env? &&
        RequestStore.store[:subforem_id].present? &&
        RequestStore.store[:subforem_id] == RequestStore.store[:root_subforem_id]
      subforem_ids = subforem_follow_ids.compact_blank
      subforem_ids_str = subforem_ids.empty? ? "-1" : subforem_ids.join(",")
      terms << "(CASE WHEN articles.subforem_id IN (#{subforem_ids_str}) THEN #{subforem_follow_weight} ELSE 0 END)"
    end

    if label_match_weight.positive? && label_names.present?
      labels_str = label_names.map { |l| self.class.connection.quote(l) }.join(",")
      label_condition = "CASE WHEN articles.cached_label_list && ARRAY[#{labels_str}]::varchar[] " \
                        "THEN #{label_match_weight} ELSE 0 END"
      terms << "(#{label_condition})"
    end

    if recency_weight.positive?
      terms << "((1.0 / (1.0 + (EXTRACT(epoch FROM (NOW() - articles.published_at)) / 3600.0))) * #{recency_weight})"
    end
    if comment_recency_weight.positive?
      terms << "((1.0 / (1.0 + (EXTRACT(epoch FROM (NOW() - articles.last_comment_at)) / 3600.0))) * " \
               "#{comment_recency_weight})"
    end
    if published_at_diversity_weight.positive?
      half = published_at_diversity_half_lookback_hours
      terms << "(POWER(LEAST(ABS((EXTRACT(epoch FROM (NOW() - articles.published_at)) / 3600.0) - #{half}) / " \
               "#{half}, 1.0), 2) * #{published_at_diversity_weight})"
    end

    if lookback_window_weight.positive?
      start_db = lookback_window.utc.to_fs(:db)
      end_db = time_of_second_latest_page_view.utc.to_fs(:db)
      terms << "(CASE WHEN articles.published_at BETWEEN '#{start_db}' AND '#{end_db}' " \
               "THEN #{lookback_window_weight} ELSE 0 END)"
    end

    if precomputed_selections_weight.positive?
      precomputed_selections = RecommendedArticlesList
        .where(user_id: user.id)
        .where("expires_at > ?", Time.current)
        .last&.article_ids || []
      selections = precomputed_selections.compact_blank
      if selections.any?
        terms << "(CASE WHEN articles.id IN (#{selections.join(',')}) THEN #{precomputed_selections_weight} ELSE 0 END)"
      end
    end

    if recent_article_suppression_rate.positive? && activity_store
      recent_ids = activity_store.recently_viewed_articles.map(&:first).compact_blank
      recent_ids_str = recent_ids.any? ? recent_ids.join(",") : "-1"
      terms << "(CASE WHEN articles.id IN (#{recent_ids_str}) THEN -#{recent_article_suppression_rate} ELSE 0 END)"
    end

    if published_today_weight.positive?
      published_since = 24.hours.ago.utc.to_fs(:db)
      terms << "(CASE WHEN articles.published_at >= '#{published_since}' THEN #{published_today_weight} ELSE 0 END)"
    end

    if general_past_day_bonus_weight.positive?
      published_since = 24.hours.ago.utc.to_fs(:db)
      terms << "(CASE WHEN articles.published_at >= '#{published_since}' " \
               "THEN #{general_past_day_bonus_weight} ELSE 0 END)"
    end

    if recently_active_past_day_bonus_weight.positive? && recent_pageviews_count.positive?
      bonus_value = recently_active_past_day_bonus_weight * recent_pageviews_count
      published_since = 24.hours.ago.utc.to_fs(:db)
      terms << "(CASE WHEN articles.published_at >= '#{published_since}' THEN #{bonus_value} ELSE 0 END)"
    end

    if recent_subforem_weight.positive? &&
        !Subforem.disabled_by_env? &&
        activity_store&.recent_subforems&.any? &&
        RequestStore.store[:root_subforem_id].present? &&
        RequestStore.store[:subforem_id] == RequestStore.store[:root_subforem_id]
      ids = activity_store.recent_subforems.compact_blank
      if ids.any?
        arr_sql = "ARRAY[#{ids.join(',')}]::bigint[]"

        terms << <<~SQL.squish
          (
            CASE
              WHEN articles.subforem_id = ANY(#{arr_sql})
              THEN #{recent_subforem_weight}
                   * COALESCE(
                       cardinality(
                         array_positions(#{arr_sql}, articles.subforem_id)
                       ),
                       0
                     )
              ELSE 0
            END
          )
        SQL
      end
    end

    terms << semantic_similarity_sql(user) if include_semantic && semantic_similarity_active?(user)

    if ai_disclosure_matching_weight.positive?
      user_setting = user.respond_to?(:setting) ? user.setting : nil
      if user_setting&.minimize_ai_feed_ai?
        terms << "(CASE WHEN articles.ai_disclosure_level = 3 THEN -#{ai_disclosure_matching_weight} " \
                 "WHEN articles.ai_disclosure_level = 5 THEN -#{ai_disclosure_matching_weight * 2} ELSE 0 END)"
      elsif user_setting&.hide_fully_autonomous_feed_ai?
        terms << "(CASE WHEN articles.ai_disclosure_level = 3 THEN -#{ai_disclosure_matching_weight} ELSE 0 END)"
      end
    end

    if autonomous_ai_penalty_weight.positive?
      terms << "(CASE WHEN articles.ai_disclosure_level = 5 THEN -#{autonomous_ai_penalty_weight} ELSE 0 END)"
    end

    terms << "(CASE WHEN articles.featured = TRUE THEN #{featured_weight} ELSE 0 END)" if featured_weight.positive?
    if favorited_weight.positive?
      terms << "(CASE WHEN articles.favorited_by_user_id IS NOT NULL THEN #{favorited_weight} ELSE 0 END)"
    end
    terms << "(CASE WHEN articles.type_of = 1 THEN #{status_weight} ELSE 0 END)" if status_weight.positive?
    terms << "(- (articles.clickbait_score * #{clickbait_score_weight}))" if clickbait_score_weight.positive?
    terms << "(articles.compellingness_score * #{compellingness_score_weight})" if compellingness_score_weight.positive?
    if language_match_weight.positive? && score_weight.positive?
      languages = resolve_user_languages(user)
      terms << "(CASE WHEN articles.language IN ('#{languages.join("','")}') THEN #{language_match_weight} ELSE 0 END)"
    end
    if randomness_weight.positive?
      terms << "((CASE WHEN articles.id IS NOT NULL THEN MOD((articles.id * 137 + #{rand(10_000)}), 1000) / 1000.0 " \
               "ELSE 0 END) * #{randomness_weight})"
    end

    total_expression = terms.any? ? terms.join(" + ") : "0"

    <<~SQL.squish
      (#{total_expression})
    SQL
  end

  def cloned_targeting_bucket(user: nil, context_type: nil, requested_bucket: nil)
    if requested_bucket.present? && NON_ALL_TARGETING_BUCKETS.include?(requested_bucket.to_s)
      requested_bucket.to_s
    elsif context_type.present? || user.present?
      self.class.targeting_bucket_for(user, context_type: context_type)
    elsif NON_ALL_TARGETING_BUCKETS.include?(targeting_bucket)
      targeting_bucket
    else
      BUCKET_FEED_CASUAL_USER
    end
  end
end
