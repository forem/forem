class Billboard < ApplicationRecord
  include AudienceSegmentTargeting
  include LiquidEmbeddable
  include Taggable
  include ProcessedHtmlFinalizable
  acts_as_taggable_on :tags
  resourcify
  belongs_to :creator, class_name: "User", optional: true
  belongs_to :page, optional: true
  belongs_to :event, optional: true
  belongs_to :billboard_campaign, optional: true

  ALLOWED_PLACEMENT_AREAS = %w[sidebar_left
                               sidebar_left_2
                               sidebar_right
                               sidebar_right_second
                               sidebar_right_third
                               feed_first
                               feed_second
                               feed_third
                               home_hero
                               footer
                               page_fixed_bottom
                               post_fixed_bottom
                               post_body_bottom
                               post_body_bottom_secondary
                               post_sidebar
                               post_sidebar_secondary
                               post_sidebar_related
                               post_comments
                               post_comments_secondary
                               post_comments_mid
                               digest_first
                               digest_second
                               external_feed
                               agent_post
                               agent_page].freeze
  ALLOWED_PLACEMENT_AREAS_HUMAN_READABLE = ["Sidebar Left (First Position)",
                                            "Sidebar Left (Second Position)",
                                            "Sidebar Right (Home first position)",
                                            "Sidebar Right (Home second position)",
                                            "Sidebar Right (Home third position)",
                                            "Home Feed First",
                                            "Home Feed Second",
                                            "Home Feed Third",
                                            "Home Hero",
                                            "Footer",
                                            "Fixed Bottom (Page)",
                                            "Fixed Bottom (Individual Post)",
                                            "Below the post body",
                                            "Below the post body (Secondary)",
                                            "Sidebar Right (Individual Post)",
                                            "Sidebar Right (Individual Post, Secondary)",
                                            "Sidebar Right (Individual Post, Related)",
                                            "Below the comment section",
                                            "Below the comment section (Secondary)",
                                            "Midway through the comment section",
                                            "Digest Email First",
                                            "Digest Email Second",
                                            "External Feed",
                                            "Agent Page (Individual Post)",
                                            "Agent Page (Home, Tag, Profile & General Pages)"].freeze

  # Placement areas shown on other sites, which load /bb/:placement_area from one of
  # Billboard.embed_origins and render the billboard in their own markup and styles.
  EMBEDDED_PLACEMENTS = %w[external_feed].freeze

  # Placement areas rendered inline as Markdown or slim HTML inside AI agent pages
  # (see AgentPages::AdProviders::BillboardProvider and docs/agent_pages.md).
  AGENT_PLACEMENTS = %w[agent_post agent_page].freeze

  # Cards for the organizations and Events an article references or shares tags with, chosen
  # by Billboards::RelatedCardSelector instead of the general rotation.
  RELATED_PLACEMENT = "post_sidebar_related".freeze

  HOME_FEED_PLACEMENTS = %w[feed_first feed_second feed_third].freeze
  POST_PLACEMENTS = %w[post_fixed_bottom
                       post_body_bottom
                       post_body_bottom_secondary
                       post_sidebar
                       post_sidebar_secondary
                       post_sidebar_related
                       post_comments
                       post_comments_secondary
                       post_comments_mid].freeze
  # Placement areas that pages load in the context of the article or page they're on
  # (see BillboardHelper#billboard_async_path)
  CONTEXTUAL_PLACEMENTS = (["page_fixed_bottom"] + POST_PLACEMENTS).freeze
  HOME_PAGE_PLACEMENTS = %w[feed_first
                            feed_second
                            feed_third
                            home_hero
                            sidebar_right
                            sidebar_right_second
                            sidebar_right_third].freeze

  COLOR_HEX_REGEXP = /\A#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{3})\z/

  MAX_TAG_LIST_SIZE = 25
  POST_WIDTH = 775
  SIDEBAR_WIDTH = 350
  LOW_IMPRESSION_COUNT = 1_000
  RANDOM_RANGE_MAX_FALLBACK = 5
  NEW_AND_PRIORITY_RANGE_MAX_FALLBACK = 35
  NEW_ONLY_RANGE_MAX_FALLBACK = 40
  ACTIVE_PLACEMENT_AREAS_CACHE_KEY = "billboard_active_placement_areas".freeze
  ACTIVE_PLACEMENT_AREAS_MEMORY_TTL = 30.seconds
  ACTIVE_PLACEMENT_AREAS_REDIS_TTL = 1.minute

  attribute :target_geolocations, :geolocation_array
  enum :display_to, { all: 0, logged_in: 1, logged_out: 2 }, prefix: true
  enum :type_of, { in_house: 0, community: 1, external: 2 }
  enum :render_mode, { forem_markdown: 0, raw: 1 }
  enum :template, { authorship_box: 0, plain: 1 }
  enum :special_behavior, { nothing: 0, delayed: 1, persistent: 2 }
  enum :browser_context, { all_browsers: 0, desktop: 1, mobile_web: 2, mobile_in_app: 3 }

  belongs_to :organization, optional: true
  has_many :billboard_events, foreign_key: :display_ad_id, inverse_of: :billboard, dependent: :destroy

  validates :placement_area, presence: true,
                             inclusion: { in: ALLOWED_PLACEMENT_AREAS }
  validates :body_markdown, presence: true
  validates :minimized_body_markdown, presence: true, if: :persistent?
  validates :organization, presence: true, if: :community?
  validates :billboard_campaign, presence: true,
                                 if: -> { billboard_campaign_id.present? && will_save_change_to_billboard_campaign_id? }
  validates :weight, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 10_000 }
  validates :max_impressions_count, :max_clicks_count,
            numericality: { only_integer: true, greater_than_or_equal_to: 0,
                            less_than_or_equal_to: BillboardCampaign::MAX_CAP }
  validates :audience_segment_type,
            inclusion: { in: AudienceSegment.type_ofs },
            allow_blank: true
  validates :color, format: COLOR_HEX_REGEXP, allow_blank: true
  validate :valid_audience_segment_match,
           :validate_in_house_hero_ads,
           :valid_manual_audience_segment,
           :validate_tag,
           :validate_geolocations,
           :validate_expiration_approval,
           :validate_delivery_cap_approval

  before_validation :process_markdown
  before_save :update_exclude_article_ids
  before_save :update_content_updated_at_if_needed
  after_save :generate_billboard_name
  after_save :refresh_audience_segment, if: :should_refresh_audience_segment?
  after_save :update_links_with_bb_param
  after_save :refresh_embedded_markdown_on_activation, if: :should_refresh_embedded_markdown_on_activation?
  after_save :update_event_counts_when_taking_down, if: -> { being_taken_down? }
  after_save :bust_billboard_cache, if: -> { being_taken_down? }
  after_save :bust_home_page_cache, if: -> { should_bust_home_page_cache? }
  after_destroy :bust_billboard_cache, if: -> { approved && published }
  after_destroy :bust_home_page_cache, if: -> { approved && published && HOME_PAGE_PLACEMENTS.include?(placement_area) }
  after_commit :enforce_delivery_limits_if_changed, on: %i[create update]
  after_commit :bust_active_placement_areas_cache, on: %i[create update destroy]

  ACTIVE_CAMPAIGN_SQL =
    "display_ads.billboard_campaign_id IS NULL OR NOT EXISTS (" \
    "SELECT 1 FROM billboard_campaigns " \
    "WHERE billboard_campaigns.id = display_ads.billboard_campaign_id " \
    "AND billboard_campaigns.expires_at IS NOT NULL " \
    "AND billboard_campaigns.expires_at <= ?)".freeze

  scope :approved_and_published, lambda {
    now = Time.current
    where(approved: true, published: true)
      .where("display_ads.expires_at IS NULL OR display_ads.expires_at > ?", now)
      .where(ACTIVE_CAMPAIGN_SQL, now)
  }

  scope :search_ads, lambda { |term|
                       where "name ILIKE :search OR processed_html ILIKE :search OR placement_area ILIKE :search",
                             search: "%#{term}%"
                     }

  scope :seldom_seen, ->(area) { where("impressions_count < ?", low_impression_count(area)).or(where(priority: true)) }
  scope :new_only, ->(area) { where("impressions_count < ?", low_impression_count(area)) }

  self.table_name = "display_ads"

  def self.active_placement_areas
    return fetch_active_placement_areas if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

    if RequestStore.store.key?(:billboard_active_placement_areas)
      return RequestStore.store[:billboard_active_placement_areas]
    end

    areas = MemoryFirstCache.fetch(
      ACTIVE_PLACEMENT_AREAS_CACHE_KEY,
      memory_expires_in: ACTIVE_PLACEMENT_AREAS_MEMORY_TTL,
      redis_expires_in: ACTIVE_PLACEMENT_AREAS_REDIS_TTL,
    ) do
      fetch_active_placement_areas
    end
    RequestStore.store[:billboard_active_placement_areas] = areas
  end

  def self.bust_active_placement_areas_cache
    RequestStore.store.delete(:billboard_active_placement_areas)
    MemoryFirstCache.delete(ACTIVE_PLACEMENT_AREAS_CACHE_KEY)
  end

  def self.fetch_active_placement_areas
    approved_and_published.distinct.pluck(:placement_area).to_set
  end
  private_class_method :fetch_active_placement_areas

  def self.for_display(area:, user_signed_in:, user_id: nil, article: nil, user_tags: nil,
                       location: nil, cookies_allowed: false, page_id: nil, user_agent: nil,
                       role_names: nil, prefer_paired_with_billboard_id: nil, fully_cached: false)
    # Check delivery rate configuration first - return nil early if rate check fails
    return unless BillboardPlacementAreaConfig.should_fetch_billboard?(
      placement_area: area,
      user_signed_in: user_signed_in,
    )
    return unless active_placement_areas.include?(area.to_s)

    if area.to_s == RELATED_PLACEMENT
      return Billboards::RelatedCardSelector.call(billboards: self, article: article, user_signed_in: user_signed_in)
    end

    permit_adjacent = article ? article.permit_adjacent_sponsors? : true

    billboards_for_display = Billboards::FilteredAdsQuery.call(
      billboards: self,
      area: area,
      user_signed_in: user_signed_in,
      article_id: article&.id,
      article_tags: article&.cached_tag_list_array || [],
      organization_id: article&.organization_id,
      permit_adjacent_sponsors: permit_adjacent,
      user_id: user_id,
      page_id: page_id,
      user_tags: user_tags,
      location: location,
      cookies_allowed: cookies_allowed,
      user_agent: user_agent,
      role_names: role_names,
      fully_cached: fully_cached,
    )

    # if prefer_paired_with_billboard_id then return
    if prefer_paired_with_billboard_id.present?
      best_paired_billboard = billboards_for_display.find do |bb|
        bb.prefer_paired_with_billboard_id == prefer_paired_with_billboard_id
      end
      return best_paired_billboard if best_paired_billboard.present?
    end

    # Select billboard using weighted random selection based on placement area config
    select_billboard_by_weighted_strategy(billboards_for_display, area, article&.id)
  end

  def self.select_billboard_by_weighted_strategy(billboards_for_display, area, article_id = nil)
    # Return nil if no billboards available without triggering an upfront query on an unloaded Relation
    return if no_billboards_available?(billboards_for_display)

    # Get weights from placement area config
    weights = BillboardPlacementAreaConfig.selection_weights_for(area)

    # Calculate total weight, filtering out any nil or negative values
    total_weight = weights.values.compact.sum { |v| [v.to_i, 0].max }
    return billboards_for_display.sample if total_weight.zero?

    # Generate random number and select strategy based on weight
    random_value = rand(total_weight)
    cumulative_weight = 0
    selected_strategy = nil

    weights.each do |strategy, weight|
      # Skip strategies with zero or negative weight
      weight_value = [weight.to_i, 0].max
      next if weight_value.zero?

      cumulative_weight += weight_value
      if random_value < cumulative_weight
        selected_strategy = strategy
        break
      end
    end

    # Execute the selected strategy
    case selected_strategy
    when "random_selection", "evenly_distributed"
      # We are always showing more of the good stuff — but we are also always testing the system to give any a chance to
      # rise to the top. This gives "not yet evaluated" stuff a chance to get some engagement and start showing up more.
      # If it doesn't get engagement, it stays in this area.
      billboards_for_display.sample
    when "new_and_priority"
      # Sample from billboards with fewer impressions or priority billboards, falling back
      # to any candidate billboard in the same query if none qualify.
      weighted_random_selection(billboards_for_display, article_id, area: area)
    when "new_only"
      # Sample from billboards with fewer impressions, falling back to top-performing
      # candidate billboards in the same query if none qualify.
      new_only_random_selection(billboards_for_display, area)
    when "weighted_performance"
      # Ads that get engagement have a higher "success rate", and among this category, we sample from the top 15 that
      # meet that criteria. Within those 15 top "success rates" likely to be clicked, there is a weighting towards the
      # top ranked outcome as well, and a steady decline over the next 15 — that's because it's not "Here are the top 15
      # pick one randomly", it is actually "Let's cut off the query at a random limit between 1 and 15 and sample from
      # that". So basically the "limit" logic will result in 15 sets, and then we sample randomly from there. The
      # "first ranked" ad will show up in all 15 sets, where as 15 will only show in 1 of the 15.
      billboards_for_display.limit(rand(1..15)).sample
    else
      # Fallback to random if strategy is unknown
      billboards_for_display.sample
    end
  end

  def self.no_billboards_available?(billboards_for_display)
    return true if billboards_for_display.nil? || billboards_for_display.try(:null_relation?)
    return billboards_for_display.empty? if billboards_for_display.is_a?(Array)

    billboards_for_display.respond_to?(:loaded?) && billboards_for_display.loaded? && billboards_for_display.empty?
  end
  private_class_method :no_billboards_available?

  def self.weighted_random_selection(relation, target_article_id = nil, area: nil)
    base_query = relation.to_sql
    return if base_query.blank?

    random_val = rand.to_f
    adjust_weight = FeatureFlag.enabled?(:article_id_adjusted_weight) && target_article_id.present?
    low_impressions = low_impression_count(area).to_i if area.present?
    native_sql = ForemNative.build_billboard_weighted_random_sql(
      base_query,
      adjust_weight ? target_article_id.to_i : nil,
      low_impressions,
      random_val,
    )
    return relation.find_by_sql(native_sql).first if native_sql

    weight_expr = if adjust_weight
                    "CASE WHEN #{target_article_id.to_i} = ANY(preferred_article_ids) THEN weight * 10 ELSE weight END"
                  else
                    "weight"
                  end
    if low_impressions
      seldom_seen_filter = "WHERE impressions_count < #{low_impressions} OR priority = TRUE"
      fallback_union = "UNION ALL (SELECT * FROM base WHERE NOT EXISTS (SELECT 1 FROM preferred) " \
                       "ORDER BY RANDOM() LIMIT 1)"
    end

    query = <<~SQL
      WITH base AS (#{base_query}),
      weighted AS (
        SELECT id,
          SUM(#{weight_expr}) OVER () AS total_weight,
          SUM(#{weight_expr}) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_weight
        FROM base
        #{seldom_seen_filter}
      ),
      preferred AS (
        SELECT id FROM weighted
        WHERE running_weight >= ? * total_weight
        ORDER BY running_weight ASC
        LIMIT 1
      )
      SELECT * FROM base
      WHERE id = (SELECT id FROM preferred)
      #{fallback_union}
      LIMIT 1
    SQL
    relation.find_by_sql([query, random_val]).first
  end

  def self.new_only_random_selection(relation, area)
    base_query = relation.to_sql
    return if base_query.blank?

    low_impressions = low_impression_count(area).to_i
    fallback_limit = rand(1..15)
    native_sql = ForemNative.build_billboard_new_only_sql(base_query, low_impressions, fallback_limit)
    return relation.find_by_sql(native_sql).first if native_sql

    query = <<~SQL
      WITH base AS (#{base_query}),
      preferred AS (SELECT * FROM base WHERE impressions_count < ? ORDER BY RANDOM() LIMIT 1)
      SELECT * FROM preferred
      UNION ALL
      (SELECT * FROM (SELECT * FROM base LIMIT ?) fallback
       WHERE NOT EXISTS (SELECT 1 FROM preferred) ORDER BY RANDOM() LIMIT 1)
      LIMIT 1
    SQL
    relation.find_by_sql([query, low_impressions, fallback_limit]).first
  end
  private_class_method :new_only_random_selection

  # Origins (e.g. "https://embed.example.com") allowed to record billboard events cross-origin.
  def self.embed_origins
    ApplicationConfig["BILLBOARD_EMBED_ORIGINS"].to_s.split(",").map(&:strip).reject(&:empty?)
  end

  def self.embed_origin?(origin)
    return false if origin.blank?

    raw = ApplicationConfig["BILLBOARD_EMBED_ORIGINS"].to_s
    return false if raw.blank?

    native = ForemNative.origin_in_comma_list(origin, raw)
    native.nil? ? embed_origins.include?(origin) : native
  end

  # Temporary ENV configs, to eventually be replaced by permanent configurations
  # once we determine what the appropriate long-term config approach is.

  def self.low_impression_count(placement_area)
    ApplicationConfig["LOW_IMPRESSION_COUNT_FOR_#{placement_area.upcase}"] ||
      ApplicationConfig["LOW_IMPRESSION_COUNT"] ||
      LOW_IMPRESSION_COUNT
  end

  def self.random_range_max(placement_area)
    selected_number = ApplicationConfig["SELDOM_SEEN_MIN_FOR_#{placement_area.upcase}"] ||
      ApplicationConfig["SELDOM_SEEN_MIN"] ||
      RANDOM_RANGE_MAX_FALLBACK
    selected_number.to_i
  end

  def self.new_and_priority_range_max(placement_area)
    selected_number = ApplicationConfig["SELDOM_SEEN_MAX_FOR_#{placement_area.upcase}"] ||
      ApplicationConfig["SELDOM_SEEN_MAX"] ||
      NEW_AND_PRIORITY_RANGE_MAX_FALLBACK
    selected_number.to_i
  end

  def self.new_only_range_max(placement_area)
    selected_number = ApplicationConfig["NEW_ONLY_MAX_FOR_#{placement_area.upcase}"] ||
      ApplicationConfig["NEW_ONLY_MAX"] ||
      NEW_ONLY_RANGE_MAX_FALLBACK
    selected_number.to_i
  end

  def self.human_readable_placement_area(area)
    index = ALLOWED_PLACEMENT_AREAS.find_index(area.to_s)
    index ? ALLOWED_PLACEMENT_AREAS_HUMAN_READABLE[index] : area.to_s
  end

  def type_of_display
    type_of.to_s.gsub("external", "partner")
  end

  def human_readable_placement_area
    self.class.human_readable_placement_area(placement_area)
  end

  def agent_placement?
    AGENT_PLACEMENTS.include?(placement_area)
  end

  def agent_disclosure_label
    return custom_display_label.strip if custom_display_label.present?
    return "Sponsored" if external?
    if community?
      return organization&.name.present? ? "From #{organization.name}" : "Community"
    end

    "Featured"
  end

  # Appends or updates `?bb=<id>` on Markdown links `[text](url)` so agent page citations
  # and clicks carry standard Forem billboard attribution without mutating raw body_markdown.
  def markdown_with_bb_param(markdown = body_markdown)
    return "" if markdown.blank?
    return markdown.to_s if id.blank?

    rewrite_markdown_links(markdown.to_s)
  end

  def validate_tag
    # check there are not too many tags
    return errors.add(:tag_list, I18n.t("models.article.too_many_tags")) if tag_list.size > MAX_TAG_LIST_SIZE

    validate_tag_name(tag_list)
  end

  def validate_geolocations
    target_geolocations.each do |geo|
      unless geo.valid?(:targeting)
        errors.add(:target_geolocations, I18n.t("models.billboard.invalid_location", location: geo.to_iso3166))
      end
    end
  end

  def validate_in_house_hero_ads
    return unless placement_area == "home_hero" && type_of != "in_house"

    errors.add(:type_of, "must be in_house if billboard is a Home Hero")
  end

  def validate_expiration_approval
    return unless expired? && approved?

    errors.add(:approved, "cannot be set to true if billboard has expired")
  end

  def validate_delivery_cap_approval
    return unless approved? && will_save_change_to_approved?
    return unless over_cap? || billboard_campaign&.delivery_limit_reached?(self)

    errors.add(:approved, "cannot be set to true once the billboard or its campaign has ended or reached a cap")
  end

  def expired?(now: Time.current)
    expires_at.present? && expires_at <= now
  end

  def has_delivery_cap?
    max_impressions_count.to_i.positive? || max_clicks_count.to_i.positive?
  end

  def delivery_limit_reached?(now: Time.current)
    expired?(now: now) || over_cap? ||
      billboard_campaign&.delivery_limit_reached?(self, now: now) == true
  end

  def over_cap?
    cap_reached?(max_impressions_count, impressions_count) || cap_reached?(max_clicks_count, clicks_count)
  end

  def cap_reached?(cap, count)
    cap.to_i.positive? && count.to_i >= cap.to_i
  end

  def audience_segment_type
    @audience_segment_type ||= audience_segment&.type_of
  end

  def audience_segment_type=(type)
    errors.delete(:audience_segment_type)
    @audience_segment_type = type
  end

  # This needs to correspond with Rails built-in method signature
  # rubocop:disable Style/OptionHash
  def as_json(options = {})
    overrides = {
      "audience_segment_type" => audience_segment_type,
      "tag_list" => cached_tag_list,
      "exclude_article_ids" => exclude_article_ids.join(","),
      "exclude_survey_ids" => exclude_survey_ids.join(","),
      "target_geolocations" => target_geolocations.map(&:to_iso3166)
    }
    super(options.merge(except: %i[tags tag_list target_geolocations])).merge(overrides)
  end
  # rubocop:enable Style/OptionHash

  # exclude_article_ids and preferred_article_ids are integer arrays, web inputs are comma-separated strings
  # ActiveRecord normalizes these in a bad way, so we are intervening
  def exclude_article_ids=(input)
    adjusted_input = input.is_a?(String) ? input.split(",") : input
    adjusted_input = adjusted_input&.filter_map { |value| value.presence&.to_i }
    write_attribute :exclude_article_ids, (adjusted_input || [])
  end

  def preferred_article_ids=(input)
    adjusted_input = input.is_a?(String) ? input.split(",") : input
    adjusted_input = adjusted_input&.filter_map { |value| value.presence&.to_i }
    write_attribute :preferred_article_ids, (adjusted_input || [])
  end

  def exclude_role_names=(input)
    adjusted_input = input.is_a?(String) ? input.split(",") : input
    write_attribute :exclude_role_names, (adjusted_input || [])
  end

  def target_role_names=(input)
    adjusted_input = input.is_a?(String) ? input.split(",") : input
    write_attribute :target_role_names, (adjusted_input || [])
  end

  def include_subforem_ids=(input)
    adjusted_input = input.is_a?(String) ? input.split(",") : input
    adjusted_input = adjusted_input&.filter_map { |value| value.presence&.to_i }
    write_attribute :include_subforem_ids, (adjusted_input || [])
  end

  def exclude_survey_ids=(input)
    adjusted_input = input.is_a?(String) ? input.split(",") : input
    adjusted_input = adjusted_input&.filter_map { |value| value.presence&.to_i }
    write_attribute :exclude_survey_ids, (adjusted_input || [])
  end

  def style_string
    return "" if color.blank?

    if placement_area.to_s.include?("fixed_")
      "border: 1px solid #{color}; border-bottom: none;"
    else
      "border: 1px solid #{color};"
    end
  end

  def update_links_with_bb_param
    modified_html = with_bb_param(processed_html)

    # Early return if the new HTML is the same as the old one
    return if modified_html == processed_html

    # Update the processed_html column with the new HTML
    update_column(:processed_html, modified_html)
  end

  def with_bb_param(html)
    return html if html.blank?

    ForemNative.billboard_append_bb_param(html, id.to_s) || legacy_with_bb_param(html)
  end

  def refresh_embedded_markdown!(bust_caches: true, retried: false)
    return false unless persisted? && forem_markdown?

    snapshot = {
      body_markdown: body_markdown,
      minimized_body_markdown: minimized_body_markdown,
      render_mode: render_mode,
      placement_area: placement_area
    }
    new_html, new_minimized_html = render_embedded_markdown_snapshot(snapshot)
    return false if embedded_html_unchanged?(new_html, new_minimized_html)

    persist_refreshed_embedded_markdown(
      snapshot,
      new_html,
      new_minimized_html,
      bust_caches: bust_caches,
      retried: retried,
    )
  rescue ActiveRecord::RecordNotFound
    false
  rescue ContentRenderer::ContentParsingError => e
    clean_error = ErrorMessages::Clean.call(e.message)
    Rails.logger.warn("Billboard #{id} refresh_embedded_markdown! failed: #{e.class}: #{clean_error}")
    false
  end

  def score
    0 # Just to allow this to repond to .score for abuse reports
  end

  # Locks the campaigns this save or destroy moves the billboard out of or into, so the campaign
  # checks in BillboardPolicy can't race a sibling's approval. Call inside the billboard's row lock.
  def lock_affected_campaigns!
    ids = [billboard_campaign_id, attribute_in_database(:billboard_campaign_id)].compact.uniq
    BillboardCampaign.where(id: ids).order(:id).lock.ids if ids.any?
  end

  # Takes the billboard (or its entire campaign) down once it, or its campaign,
  # has expired or reached a delivery cap.
  def check_and_handle_delivery_limits
    Billboards::EnforceDeliveryLimits.enforce_for_billboard!(self)
  end

  # Check if a user should be excluded from seeing this billboard based on survey completion
  def exclude_user_due_to_survey_completion?(user)
    return false unless exclude_survey_completions?
    return false if user.blank?
    return false if exclude_survey_ids.blank?

    SurveyCompletion.user_completed_any?(user: user, survey_ids: exclude_survey_ids)
  end

  def render_preview_html(markdown)
    return if markdown.blank?

    if render_mode == "forem_markdown"
      renderer = ContentRenderer.new(markdown, source: self, user: creator)
      renderer.process(raise_liquid_errors: true,
                       prefix_images_options: { width: prefix_width,
                                                quality: 100,
                                                synchronous_detail_detection: false }).processed_html.delete("\n")
    else
      Html::Parser.new(markdown)
        .prefix_all_images(width: 880, quality: 100, synchronous_detail_detection: false).html
    end
  end

  private

  def rewrite_markdown_links(text)
    result = +""
    cursor = 0
    pattern = /(!?\[(?:\\.|[^\[\]]|\[[^\]]*\])*\]\()/

    while (match = pattern.match(text, cursor))
      result << text[cursor...match.end(0)]
      cursor = match.end(0)
      next if match[1].start_with?("!")

      span = parse_markdown_link_destination(text, cursor)
      next unless span

      href, href_start, href_end = span
      decoded_href = CGI.unescapeHTML(href)
      result << text[cursor...href_start]
      result << (decoded_href.start_with?("http://", "https://", "/") ? append_bb_query_param(decoded_href) : href)
      cursor = href_end
    end

    result << text[cursor..]
    result
  end

  def parse_markdown_link_destination(text, start_index)
    i = start_index
    i += 1 while i < text.length && (text[i] == " " || text[i] == "\t")
    return if i >= text.length

    if text[i] == "<"
      parse_angle_link_destination(text, i)
    else
      parse_bare_link_destination(text, i)
    end
  end

  def parse_angle_link_destination(text, open_index)
    i = open_index + 1
    while i < text.length
      ch = text[i]
      return if ["\n", "<"].include?(ch)

      if ch == ">"
        return unless link_closes_after?(text, i + 1)

        return [text[(open_index + 1)...i], open_index + 1, i]
      end

      i += ch == "\\" && i + 1 < text.length ? 2 : 1
    end
    nil
  end

  def parse_bare_link_destination(text, href_start)
    i = href_start
    paren_depth = 0

    while i < text.length
      ch = text[i]
      break if ch.match?(/\s/) || (ch == ")" && paren_depth.zero?)

      if ch == "\\" && i + 1 < text.length
        i += 2
        next
      end

      paren_depth += 1 if ch == "("
      paren_depth -= 1 if ch == ")"
      i += 1
    end

    return unless paren_depth.zero? && i > href_start && link_closes_after?(text, i)

    [text[href_start...i], href_start, i]
  end

  def link_closes_after?(text, index)
    return false if index >= text.length
    return true if text[index] == ")"

    text[index..].match?(/\A\s+(?:"(?:\\.|[^"])*"|'(?:\\.|[^'])*'|\((?:\\.|[^)])*\))?\s*\)/)
  end

  def append_bb_query_param(href)
    uri = URI.parse(href)
    existing_params = URI.decode_www_form(uri.query || "")
    bb_index = existing_params.find_index { |param| param[0] == "bb" }
    if bb_index
      existing_params[bb_index][1] = id.to_s
    else
      existing_params << ["bb", id.to_s]
    end
    uri.query = URI.encode_www_form(existing_params)
    uri.to_s
  rescue URI::InvalidURIError
    href
  end

  # Billboards never contain legacy `{% runkit %}` embeds, so `processed_html_final` only applies
  # the Cloudflare Images domain rewrite.
  def finalize_legacy_code_html?
    false
  end

  def legacy_with_bb_param(html)
    # Parse the html with Nokogiri
    full_html = "<html><head></head><body>#{html}</body></html>"
    doc = Nokogiri::HTML(full_html)
    # Iterate over all the <a> tags
    doc.css("a").each do |link|
      href = link["href"]
      next unless href.present? && href.start_with?("http", "/")

      begin
        uri = URI.parse(href)
      rescue URI::InvalidURIError
        next
      end
      existing_params = URI.decode_www_form(uri.query || "")
      # Check if 'bb' parameter exists and update it or append if not exists
      bb_param_index = existing_params.find_index { |param| param[0] == "bb" }
      if bb_param_index
        existing_params[bb_param_index][1] = id.to_s # Update existing 'bb' parameter
      else
        existing_params << ["bb", id.to_s] # Append new 'bb' parameter
      end
      uri.query = URI.encode_www_form(existing_params)
      link["href"] = uri.to_s
    end

    # Extract and return only the inner HTML of the body
    modified_html = doc.at("body").inner_html
    modified_html.gsub!(/href="([^"]*)&amp;([^"]*)"/, 'href="\1&\2"')
    modified_html
  end

  def update_content_updated_at_if_needed
    # Only update content_updated_at when content-related fields change
    content_fields = %w[body_markdown minimized_body_markdown name placement_area color template render_mode
                        isolate_content]
    
    return unless content_fields.any? { |field| will_save_change_to_attribute?(field) }
    
    self.content_updated_at = Time.current
  end

  def update_exclude_article_ids
    return unless body_markdown_changed?

    self.exclude_article_ids = compute_updated_exclude_article_ids(processed_html_was, processed_html)
  end

  def compute_updated_exclude_article_ids(previous_html, next_html)
    old_paths = extract_internal_article_paths(previous_html)
    new_paths = extract_internal_article_paths(next_html)
    return exclude_article_ids.to_a if old_paths == new_paths

    removed_paths = old_paths - new_paths
    added_paths = new_paths - old_paths

    removed_ids = removed_paths.any? ? Article.where(path: removed_paths).ids : []
    added_ids = added_paths.any? ? Article.where(path: added_paths).ids : []

    ((exclude_article_ids.to_a - removed_ids) + added_ids).uniq
  end

  def extract_internal_article_paths(html)
    return [] if html.blank?
    return [] unless html.include?("<a") || html.include?("<A")

    internal_hosts = normalized_internal_hosts
    ForemNative.billboard_extract_internal_article_paths(html, internal_hosts) ||
      legacy_extract_internal_article_paths(html, internal_hosts)
  end

  def normalized_internal_hosts
    internal_hosts = [
      ApplicationConfig["APP_DOMAIN"],
      Settings::General.app_domain,
      URI.parse(URL.url).host,
    ]
    internal_hosts += Subforem.cached_domains if defined?(Subforem)
    internal_hosts.compact.map { |h| h.downcase.delete_prefix("www.") }.uniq
  end

  def legacy_extract_internal_article_paths(html, internal_hosts)
    paths = []
    doc = Nokogiri::HTML("<html><body>#{html}</body></html>")

    doc.css("a").each do |link|
      href = link["href"]
      next unless href.present? && href.start_with?("http", "/")

      begin
        uri = URI.parse(href)
        host = uri.host&.downcase&.delete_prefix("www.")
        next unless host.nil? || internal_hosts.include?(host)

        path = uri.path
        paths << path.chomp("/").downcase if path.present? && path != "/"
      rescue URI::InvalidURIError
        next
      end
    end
    paths.uniq
  end

  def update_event_counts_when_taking_down
    Billboards::DataUpdateWorker.perform_async(id)
  end

  def being_taken_down?
    # Only trigger if both approved and published were true before this save.
    return false unless approved_before_last_save && published_before_last_save

    # Check if approved changed from true to false or published changed from true to false.
    (saved_change_to_approved? && !approved) || (saved_change_to_published? && !published)
  end

  def should_bust_home_page_cache?
    return false unless HOME_PAGE_PLACEMENTS.include?(placement_area) || HOME_PAGE_PLACEMENTS.include?(placement_area_before_last_save)

    content_fields = %w[body_markdown minimized_body_markdown name placement_area color template render_mode
                        isolate_content]

    was_active = approved_before_last_save && published_before_last_save
    is_active = approved && published

    # Bust if it is transitioning to active or inactive
    return true if was_active != is_active

    # Bust if it's currently active and content was updated
    return true if is_active && content_fields.any? { |field| saved_change_to_attribute?(field) }

    false
  end

  def bust_billboard_cache
    EdgeCache::PurgeByKey.call(record_key)
  end

  def bust_home_page_cache
    EdgeCache::PurgeByKey.call("main_app_home_page", fallback_paths: "/")
  end

  def generate_billboard_name
    return unless name.nil?

    self.name = "Billboard #{id}"
    save!
  end

  def process_markdown
    if reprocess_body_markdown?
      self.processed_html = render_markdown_field(body_markdown)
      @rendered_body_markdown = body_markdown
    end

    if reprocess_minimized_body_markdown?
      self.minimized_processed_html = render_markdown_field(minimized_body_markdown)
      @rendered_minimized_body_markdown = minimized_body_markdown
    end
  rescue ContentRenderer::ContentParsingError => e
    errors.add(:base, ErrorMessages::Clean.call(e.message))
  end

  def reprocess_body_markdown?
    body_markdown_changed? || render_mode_changed? || placement_area_changed? ||
      (defined?(@rendered_body_markdown) && @rendered_body_markdown != body_markdown)
  end

  def reprocess_minimized_body_markdown?
    minimized_body_markdown_changed? || render_mode_changed? || placement_area_changed? ||
      (defined?(@rendered_minimized_body_markdown) && @rendered_minimized_body_markdown != minimized_body_markdown)
  end

  def render_markdown_field(markdown)
    return if markdown.blank?
    return extracted_process_markdown(markdown) if render_mode == "forem_markdown"

    Html::Parser.new(markdown)
      .prefix_all_images(width: 880, quality: 100, synchronous_detail_detection: true).html
  end

  def extracted_process_markdown(markdown)
    renderer = ContentRenderer.new(markdown || "", source: self, user: creator)
    processed = renderer.process(prefix_images_options: { width: prefix_width,
                                                           quality: 100,
                                                           synchronous_detail_detection: true }).processed_html
    processed.delete("\n")
  end

  def render_embedded_markdown_snapshot(snapshot)
    new_html = with_bb_param(render_markdown_field(snapshot[:body_markdown]))
    new_minimized_html = if snapshot[:minimized_body_markdown].present?
                           render_markdown_field(snapshot[:minimized_body_markdown])
                         end
    [new_html, new_minimized_html]
  end

  def embedded_html_unchanged?(new_html, new_minimized_html)
    LiquidEmbedReference.semantically_equal_html?(new_html, processed_html) &&
      LiquidEmbedReference.semantically_equal_html?(new_minimized_html, minimized_processed_html)
  end

  def persist_refreshed_embedded_markdown(snapshot, new_html, new_minimized_html, bust_caches:, retried:)
    now = Time.current
    attrs = {
      processed_html: new_html,
      minimized_processed_html: new_minimized_html,
      exclude_article_ids: compute_updated_exclude_article_ids(processed_html, new_html),
      content_updated_at: now,
      updated_at: now
    }

    if self.class.where(id: id, **snapshot).update_all(attrs).zero?
      return false if retried

      reload
      return refresh_embedded_markdown!(bust_caches: bust_caches, retried: true)
    end

    assign_attributes(attrs)
    clear_attribute_changes(attrs.keys)
    bust_active_billboard_caches(now) if bust_caches
    true
  end

  def bust_active_billboard_caches(now)
    return unless approved? && published? && (expires_at.nil? || expires_at > now)

    bust_billboard_cache
    bust_home_page_cache if HOME_PAGE_PLACEMENTS.include?(placement_area)
  end

  def should_refresh_embedded_markdown_on_activation?
    return false unless forem_markdown? && current_markdown_has_liquid_tag?
    return false if markdown_or_placement_saved_change?

    now = Time.current
    is_active = billboard_active_at?(approved?, published?, expires_at, now)
    was_active = billboard_active_at?(
      approved_before_last_save,
      published_before_last_save,
      expires_at_before_last_save,
      now,
    )
    is_active && !was_active
  end

  def markdown_or_placement_saved_change?
    saved_change_to_body_markdown? || saved_change_to_minimized_body_markdown? ||
      saved_change_to_render_mode? || saved_change_to_placement_area?
  end

  def billboard_active_at?(is_approved, is_published, expiration, now)
    (is_approved == true) && (is_published == true) && (expiration.nil? || expiration > now)
  end

  def refresh_embedded_markdown_on_activation
    bust_billboard_cache if refresh_embedded_markdown!(bust_caches: false)
  end

  def prefix_width
    placement_area&.include?("sidebar") ? SIDEBAR_WIDTH : POST_WIDTH
  end

  def refresh_audience_segment
    AudienceSegmentRefreshWorker.perform_async(audience_segment_id)
  end

  def should_refresh_audience_segment?
    change_relevant_to_audience = saved_change_to_approved? ||
      saved_change_to_published? ||
      saved_change_to_audience_segment_id?

    change_relevant_to_audience &&
      audience_segment &&
      audience_segment.updated_at < 1.day.ago
  end

  def valid_audience_segment_match
    return if audience_segment.blank? || audience_segment_type.blank?

    errors.add(:audience_segment_type) if audience_segment.type_of.to_s != audience_segment_type.to_s
  end

  def valid_manual_audience_segment
    return if audience_segment_type != "manual"

    errors.add(:audience_segment_type) if audience_segment.blank?
  end

  def enforce_delivery_limits_if_changed
    if previously_new_record?
      return unless billboard_campaign_id.present? && (impressions_count.to_i.positive? || clicks_count.to_i.positive?)
    else
      return unless saved_change_to_max_impressions_count? || saved_change_to_max_clicks_count? ||
        saved_change_to_expires_at? || saved_change_to_billboard_campaign_id?
    end

    check_and_handle_delivery_limits
  end

  def bust_active_placement_areas_cache
    self.class.bust_active_placement_areas_cache
  end
end
