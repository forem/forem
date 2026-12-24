class Event < ApplicationRecord
  resourcify
  include Taggable
  acts_as_taggable_on :tags

  begin
    has_neighbors :semantic_embedding if column_names.include?("semantic_embedding")
  rescue ActiveRecord::NoDatabaseError, ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
    # The database or events table may not exist during setup.
  end

  belongs_to :user, optional: true
  belongs_to :organization, optional: true
  belongs_to :page, optional: true

  has_many :billboards, dependent: :destroy
  has_many :event_signups, dependent: :destroy
  has_many :signed_up_users, through: :event_signups, source: :user
  has_many :event_speakers, -> { order(:position, :id) }, inverse_of: :event, dependent: :destroy
  has_many :emails, dependent: :nullify
  has_many :pages, inverse_of: :event, dependent: :destroy
  has_many :articles, dependent: :nullify
  has_many :child_event_memberships,
           class_name: "EventMembership",
           foreign_key: :parent_event_id,
           inverse_of: :parent_event,
           dependent: :destroy
  has_many :sub_events, through: :child_event_memberships, source: :child_event
  has_many :parent_event_memberships,
           class_name: "EventMembership",
           foreign_key: :child_event_id,
           inverse_of: :child_event,
           dependent: :destroy
  has_many :parent_events, through: :parent_event_memberships, source: :parent_event

  enum :type_of, { live_stream: 0, takeover: 1, other: 2, challenge: 3, meetup: 4, conference: 5 }
  enum :broadcast_config, { no_broadcast: 0, tagged_broadcast: 1, global_broadcast: 2 }

  validate :validate_embedding_values
  validates :title, presence: true
  validates :start_time, presence: true
  validates :end_time, presence: true
  validates :event_name_slug, presence: true,
                              format: { with: /\A[a-z0-9-]+\z/, message: "can only contain lowercase letters, numbers, and dashes" }
  validates :event_variation_slug, presence: true,
                                   format: { with: /\A[a-z0-9-]+\z/, message: "can only contain lowercase letters, numbers, and dashes" }, uniqueness: { scope: :event_name_slug, case_sensitive: false }
  validate :end_time_after_start_time
  validates :primary_stream_url,
            format: { with: %r{\Ahttps://(www\.)?(youtube\.com|youtu\.be|twitch\.tv|player\.twitch\.tv|streamyard\.com)/.*\z}, message: "must be a valid HTTPS YouTube, Twitch, or Streamyard URL" }, allow_blank: true
  validates :page, presence: true, if: :delegate_to_page?
  validates :bg_color_hex,
            format: { with: /\A#[0-9a-fA-F]{6}\z/, message: "must be a valid 6-digit hex color (e.g. #3B49DF)" },
            allow_blank: true
  validate :validate_owned_page_slug_sync,
           on: :update,
           if: -> { event_name_slug_changed? || event_variation_slug_changed? }

  before_validation :set_default_bg_color_hex
  before_validation :sync_elevation_flags
  before_save :format_stream_urls
  before_save :evaluate_markdown, if: :body_markdown_changed?
  after_update :sync_owned_page_slugs,
               if: -> { saved_change_to_event_name_slug? || saved_change_to_event_variation_slug? }
  after_update :publish_challenge_schedule_after_commit, if: :challenge_schedule_changed?
  before_destroy :capture_owned_page_fallback_paths, prepend: true
  after_commit :ensure_broadcast_billboards_and_workers, on: %i[create update], unless: :embedding_only_change?
  after_commit :bust_upcoming_events_cache, on: %i[create update destroy], unless: :embedding_only_change?
  after_commit :bust_active_broadcast_events_cache, on: %i[create update destroy], unless: :embedding_only_change?
  after_commit -> { self.class.bust_published_time_spans_cache },
               on: %i[create update destroy],
               unless: :embedding_only_change?
  after_commit :purge_event_edge_cache, on: %i[update destroy], unless: :embedding_only_change?
  after_commit :purge_speaker_profile_caches_on_change, on: %i[create update destroy], unless: :embedding_only_change?

  scope :published, -> { where(published: true) }
  scope :elevated, -> { where(elevated: true) }
  scope :priority_elevated, -> { where(priority_elevation: true) }
  scope :top_level, -> { where.not(id: EventMembership.select(:child_event_id)) }
  scope :top_level_published, lambda {
    where.not(
      id: EventMembership.joins(:parent_event)
                         .where(parent_event: { published: true })
                         .select(:child_event_id),
    )
  }
  scope :top_level_active_published, lambda { |at = Time.current|
    where.not(
      id: EventMembership.joins(:parent_event)
                         .where(parent_event: { published: true, end_time: at.. })
                         .select(:child_event_id),
    )
  }

  MAX_VECTOR_COMPONENT = 3.4028234663852886e38 # pgvector stores single-precision floats.
  DEFAULT_HEX_COLORS = ["#3B49DF", "#0D9488", "#7C3AED", "#DB2777", "#D97706"].freeze
  ACTIVE_BROADCAST_EVENTS_CACHE_KEY = "active_broadcast_events".freeze
  ACTIVE_BROADCAST_EVENTS_MEMORY_TTL = 15.seconds
  ACTIVE_BROADCAST_EVENTS_REDIS_TTL = 30.seconds
  PUBLISHED_TIME_SPANS_GENERATION_KEY = "published_event_time_spans/generation".freeze

  # Challenges a post enters: published challenges running at `at` whose every
  # tag the post carries. Recurring series (weekend challenges) reuse the same
  # tags, so the time window is what tells their runs apart.
  def self.challenges_entered_by(tag_names, at:)
    return none if tag_names.blank?

    published.challenge
      .where.not(tags_array: [])
      .where("tags_array <@ ARRAY[?]::text[]", tag_names)
      .where("start_time <= :at AND end_time >= :at", at: at)
  end

  def self.active_broadcast_events
    return fetch_active_broadcast_events if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

    if RequestStore.store.key?(:active_broadcast_events)
      return RequestStore.store[:active_broadcast_events]
    end

    events = MemoryFirstCache.fetch(
      ACTIVE_BROADCAST_EVENTS_CACHE_KEY,
      memory_expires_in: ACTIVE_BROADCAST_EVENTS_MEMORY_TTL,
      redis_expires_in: ACTIVE_BROADCAST_EVENTS_REDIS_TTL,
    ) do
      fetch_active_broadcast_events
    end
    RequestStore.store[:active_broadcast_events] = events
  end

  def self.bust_active_broadcast_events_cache
    RequestStore.store.delete(:active_broadcast_events)
    MemoryFirstCache.delete(ACTIVE_BROADCAST_EVENTS_CACHE_KEY)
  end

  def self.published_time_spans
    return fetch_published_time_spans.unpack("q<*") if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

    key = "published_event_time_spans/#{published_time_spans_generation}"
    Rails.cache.fetch(key, expires_in: 60.seconds) { uncached { fetch_published_time_spans } }.unpack("q<*")
  end

  def self.bust_published_time_spans_cache
    return if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

    3.times { return if Rails.cache.write(PUBLISHED_TIME_SPANS_GENERATION_KEY, SecureRandom.hex(8)) }
    Rails.cache.delete(PUBLISHED_TIME_SPANS_GENERATION_KEY)
  end

  def self.youtube_live_chat_url?(url)
    url.to_s.strip.match?(%r{\Ahttps?://(?:www\.)?youtube\.com/live_chat\b}i)
  end

  def self.fetch_active_broadcast_events
    published
      .where.not(broadcast_config: "no_broadcast")
      .where("start_time <= ? AND end_time >= ?", 15.minutes.from_now, 5.minutes.ago)
      .select(:id, :broadcast_config, :start_time, :end_time, :tags_array)
      .to_a
  end
  private_class_method :fetch_active_broadcast_events

  # Pack [type_id, start_usec, end_usec] triples into one binary string to reduce cache serialization overhead.
  def self.fetch_published_time_spans
    ints = []
    published.pluck(:type_of, :start_time, :end_time).each do |type_of, s, e|
      next unless s && e

      ints.push(type_ofs.fetch(type_of, -1), (s.tv_sec * 1_000_000) + s.tv_usec, (e.tv_sec * 1_000_000) + e.tv_usec)
    end
    ints.pack("q<*")
  end

  def self.published_time_spans_generation
    gen = Rails.cache.read(PUBLISHED_TIME_SPANS_GENERATION_KEY)
    return gen if gen

    gen = SecureRandom.hex(8)
    return gen if Rails.cache.write(PUBLISHED_TIME_SPANS_GENERATION_KEY, gen, unless_exist: true)

    Rails.cache.read(PUBLISHED_TIME_SPANS_GENERATION_KEY) || gen
  end
  private_class_method :fetch_published_time_spans, :published_time_spans_generation

  mount_uploader :cover_image, EventCoverImageUploader
  mount_uploader :banner_image, EventBannerImageUploader

  def set_default_bg_color_hex
    return if bg_color_hex.present?

    first_supported = tags.detect { |t| t.supported? && t.bg_color_hex.present? }
    self.bg_color_hex = first_supported.bg_color_hex if first_supported.present?
  end

  def background_hex_color
    return bg_color_hex if bg_color_hex.present?

    color_index = (id || title.to_s.bytes.sum) % DEFAULT_HEX_COLORS.size
    DEFAULT_HEX_COLORS[color_index]
  end

  def gradient_background_css
    base_hex = background_hex_color
    dark_hex = adjust_hex_brightness(base_hex, 0.65)
    "linear-gradient(135deg, #{base_hex} 0%, #{dark_hex} 100%)"
  end

  def adjust_hex_brightness(hex, factor)
    clean_hex = hex.to_s.delete("#")
    return "#18181A" unless clean_hex.match?(/\A[0-9a-fA-F]{6}\z/)

    r = (clean_hex[0..1].to_i(16) * factor).round.clamp(0, 255)
    g = (clean_hex[2..3].to_i(16) * factor).round.clamp(0, 255)
    b = (clean_hex[4..5].to_i(16) * factor).round.clamp(0, 255)

    format("#%<r>02x%<g>02x%<b>02x", r: r, g: g, b: b)
  end

  def social_image_url
    if cover_image.present?
      if cover_image.respond_to?(:social) && cover_image.social.present? && cover_image.social.url.present?
        cover_image.social.url
      else
        cover_image.url
      end
    else
      Settings::General.main_social_image.to_s
    end
  end

  def banner_image_url
    banner_image.presence&.url || data&.dig("banner_image_url").presence
  end

  # Neighbor calls finite? on each element. Reject nonnumbers before it casts the vector.
  def semantic_embedding=(values)
    @invalid_embedding = !values.nil? && !valid_embedding_values?(values)
    super(@invalid_embedding ? nil : values)
  end

  # Keep rendered content and vectors out of event responses.
  def serializable_hash(options = nil)
    options = (options || {}).dup
    options[:except] = Array(options[:except]) + %i[body_markdown processed_html semantic_embedding]
    super
  end

  # The event page shows the rendered markdown body when present, and falls
  # back to the short description otherwise.
  def body_html
    return processed_html.html_safe if body_markdown.present? && processed_html.present? # rubocop:disable Rails/OutputSafety

    ForemNative.simple_format_html(description)&.html_safe || # rubocop:disable Rails/OutputSafety
      ActionController::Base.helpers.simple_format(description)
  end

  def path
    "/events/#{event_name_slug}/#{event_variation_slug}"
  end

  def live?(at = Time.current)
    start_time.present? && end_time.present? && start_time <= at && end_time >= at
  end

  def started?(at = Time.current)
    start_time.present? && start_time <= at
  end

  def upcoming?(at = Time.current)
    start_time.present? && start_time > at
  end

  def ended?(at = Time.current)
    end_time.present? && end_time < at
  end

  def stream_embed_url(at: Time.current, forced_live: false)
    return primary_stream_url if primary_stream_url.blank? || forced_live || !ended?(at)

    primary_stream_url.gsub(/([?&])autoplay=1\b/, '\1autoplay=0')
  end

  def articles_visible?(at = Time.current)
    allow_articles? && started?(at)
  end

  def accepting_articles?(at: Time.current, as_admin: false)
    return false unless allow_articles?

    as_admin || (published? && live?(at))
  end

  def visible_articles(at = Time.current)
    return Article.none unless articles_visible?(at)

    articles.published
  end

  def formatted_date_range
    return "" if start_time.blank?

    start_date = start_time.to_date
    end_date = (end_time || start_time).to_date

    if start_date == end_date
      start_date.strftime("%b %-d").upcase
    elsif start_date.month == end_date.month && start_date.year == end_date.year
      "#{start_date.strftime('%b %-d').upcase} - #{end_date.strftime('%-d')}"
    else
      "#{start_date.strftime('%b %-d').upcase} - #{end_date.strftime('%b %-d').upcase}"
    end
  end

  # The zone that the event's dates are shown in, from data["time_zone"]
  # (for example "America/Los_Angeles").  Falls back to the app time zone.
  def time_zone
    ActiveSupport::TimeZone[data&.dig("time_zone").to_s] || Time.zone
  end

  def location_display
    data&.dig("location") || data&.dig(:location) || "Everywhere, Worldwide"
  end

  def format_pill_label
    custom_format = data&.dig("format") || data&.dig(:format)
    return custom_format.to_s.upcase if custom_format.present?

    case type_of
    when "live_stream"
      "DIGITAL"
    when "challenge"
      "CHALLENGE"
    when "takeover"
      "TAKEOVER"
    when "meetup"
      "MEETUP"
    when "conference"
      "CONFERENCE"
    else
      "EVENT"
    end
  end

  def signup_button_text(signed_up: false)
    if challenge?
      signed_up ? "Signed Up" : "Sign Up"
    else
      signed_up ? "Interested" : "I'm Interested"
    end
  end

  def signup_confirm_message
    if challenge?
      "Are you sure you want to cancel your sign up?"
    else
      "Are you sure you want to cancel your interest?"
    end
  end

  # Shared by the challenge_signed_up and challenge_submitted CDP events.
  def challenge_trackable_properties
    {
      "challenge_id" => id,
      "challenge_slug" => event_variation_slug,
      "challenge_title" => title
    }
  end

  def ordered_pages
    pages.non_embed_html.order(:position, :created_at, :id)
  end

  def ordered_embed_pages
    pages.embed_html.order(:created_at, :id)
  end

  def main_page
    pages.non_embed_html.find_by(slug: page_slug_for(Page::SHOWCASE_SLUG_SUFFIX))
  end
  alias showcase_page main_page

  def readme_page?
    main_page.present?
  end

  def navigation_pages
    ordered_pages.where(show_in_navigation: true)
  end

  def page_slug_prefix
    "events/#{event_name_slug}/#{event_variation_slug}"
  end

  def page_slug_for(suffix)
    "#{page_slug_prefix}/#{suffix}"
  end

  def embed_page_slug_for(suffix)
    "#{page_slug_prefix}/embed/#{suffix}"
  end

  def sub_event_schedule(include_drafts: false, at: Time.current, memberships: nil)
    Events::SubEventSchedule.new(self, include_drafts: include_drafts, at: at, memberships: memberships)
  end

  def ancestor_event_ids
    return [] if id.blank?

    EventMembership.ancestor_depths_for(id).keys
  end

  def descendant_event_ids
    return [] if id.blank?

    EventMembership.descendant_depths_for(id).keys
  end

  def purge_hierarchy_edge_cache!
    EdgeCache::PurgeByKeyWorker.perform_async(record_key, event_edge_cache_fallback_paths)
    bust_upcoming_events_cache if elevated?
  end

  private

  def valid_embedding_values?(values)
    values.is_a?(Array) && values.all? do |value|
      value.is_a?(Numeric) && value.real? && value.to_f.abs <= MAX_VECTOR_COMPONENT
    end
  end

  def validate_embedding_values
    errors.add(:semantic_embedding, :invalid) if @invalid_embedding
  end

  def embedding_only_change?
    return false if destroyed? || previous_changes.empty?

    previous_changes.except("updated_at", "semantic_embedding").all? do |key, (before, after)|
      key == "cached_tag_list" && before.blank? && after.blank?
    end
  end

  def challenge_schedule_changed?
    challenge? && published? &&
      (saved_change_to_start_time? || saved_change_to_end_time? || saved_change_to_published?(to: true))
  end

  def publish_challenge_schedule_after_commit
    challenge_id = id
    ActiveRecord.after_all_transactions_commit { Events::PublishChallengeSchedule.call(challenge_id) }
  end

  def sync_elevation_flags
    if elevated_changed? && !elevated?
      self.priority_elevation = false
    elsif priority_elevation? && !elevated?
      self.elevated = true
    end
  end

  def validate_owned_page_slug_sync
    return if errors[:event_name_slug].any? || errors[:event_variation_slug].any?

    old_name = event_name_slug_was || event_name_slug
    old_var = event_variation_slug_was || event_variation_slug
    old_prefix = "events/#{old_name}/#{old_var}/"
    new_prefix = "#{page_slug_prefix}/"
    return if old_prefix == new_prefix

    owned_pages_with_slug_prefix(old_prefix).find_each do |owned_page|
      owned_page.association(:event).target = self
      owned_page.slug = "#{new_prefix}#{owned_page.slug.delete_prefix(old_prefix)}"
      next if owned_page.valid?

      errors.add(:base, owned_page.errors.full_messages.to_sentence)
      break
    end
  end

  def sync_owned_page_slugs
    old_name = saved_change_to_event_name_slug&.first || event_name_slug
    old_var = saved_change_to_event_variation_slug&.first || event_variation_slug
    old_prefix = "events/#{old_name}/#{old_var}/"
    new_prefix = "#{page_slug_prefix}/"
    return if old_prefix == new_prefix

    owned_pages_with_slug_prefix(old_prefix).find_each do |owned_page|
      owned_page.association(:event).target = self
      new_slug = "#{new_prefix}#{owned_page.slug.delete_prefix(old_prefix)}"
      next if owned_page.update(slug: new_slug)

      errors.add(:base, owned_page.errors.full_messages.to_sentence)
      raise ActiveRecord::Rollback
    end
  rescue ActiveRecord::RecordNotUnique
    errors.add(:base, I18n.t("models.event.owned_page_slug_taken"))
    raise ActiveRecord::Rollback
  end

  def owned_pages_with_slug_prefix(prefix)
    escaped_prefix = ActiveRecord::Base.sanitize_sql_like(prefix)
    pages.where("slug LIKE ?", "#{escaped_prefix}%")
  end

  def capture_owned_page_fallback_paths
    @destroyed_owned_page_fallback_paths = owned_page_fallback_paths_for(path)
    @destroyed_speaker_user_ids = published? ? speaker_profile_user_ids(include_children: conference?) : []
  end

  def purge_event_edge_cache
    return unless destroyed? || previous_changes.except("updated_at").any?

    EdgeCache::PurgeByKeyWorker.perform_async(record_key, event_edge_cache_fallback_paths)
    return if destroyed?

    parent_events.find_each(&:purge_hierarchy_edge_cache!)
  end

  def purge_speaker_profile_caches_on_change
    user_ids = affected_speaker_profile_user_ids
    user_ids.each { |user_id| Users::BustCacheWorker.perform_async(user_id) }
  end

  def affected_speaker_profile_user_ids
    return Array(@destroyed_speaker_user_ids) if destroyed?
    return speaker_profile_user_ids(include_children: false) if previously_new_record? && published?
    return [] unless published? || previous_changes.dig("published", 0)

    parent_changed = conference_display_changed?
    return [] unless speaker_display_changed? || parent_changed

    speaker_profile_user_ids(include_children: parent_changed)
  end

  def speaker_display_changed?
    time_zone_changed = previous_changes["data"]&.then do |old_data, new_data|
      old_data&.dig("time_zone") != new_data&.dig("time_zone")
    end
    time_zone_changed || (
      previous_changes.keys & %w[published title start_time event_name_slug event_variation_slug]
    ).any?
  end

  def conference_display_changed?
    (conference? || previous_changes.dig("type_of", 0) == "conference") &&
      (previous_changes.keys & %w[published title type_of]).any?
  end

  def speaker_profile_user_ids(include_children:)
    direct = event_speakers.reorder(nil).where.not(user_id: nil).distinct.pluck(:user_id)
    return direct unless include_children

    child_ids = EventSpeaker.where(event_id: sub_events.published.select(:id))
      .where.not(user_id: nil).distinct.pluck(:user_id)
    (direct | child_ids)
  end

  def event_edge_cache_fallback_paths
    current_base = path
    paths = [current_base]

    if destroyed?
      paths.concat(Array(@destroyed_owned_page_fallback_paths))
    else
      old_base = previous_event_base_path
      paths << old_base if old_base
      owned_pages_snapshot = pages.pluck(:slug, :template)
      paths.concat(owned_page_fallback_paths_for(current_base, owned_pages_snapshot))
      paths.concat(owned_page_fallback_paths_for(old_base, owned_pages_snapshot)) if old_base
    end

    paths.uniq
  end

  def previous_event_base_path
    return unless previous_changes.key?("event_name_slug") || previous_changes.key?("event_variation_slug")

    old_name = previous_changes.dig("event_name_slug", 0) || event_name_slug
    old_var = previous_changes.dig("event_variation_slug", 0) || event_variation_slug
    "/events/#{old_name}/#{old_var}"
  end

  def owned_page_fallback_paths_for(base_path, rows = pages.pluck(:slug, :template))
    rows.filter_map do |page_slug, template|
      suffix = page_slug.to_s.split("/").last
      next if suffix.blank?

      if template == Page::EMBED_HTML_TEMPLATE
        "#{base_path}/embed/#{suffix}?mode=embed"
      else
        "#{base_path}/p/#{suffix}"
      end
    end
  end

  def evaluate_markdown
    if body_markdown.blank?
      self.processed_html = nil
      return
    end

    renderer = ContentRenderer.new(body_markdown, source: organization, user: user)
    self.processed_html = renderer.process.processed_html
  rescue ContentRenderer::ContentParsingError => e
    errors.add(:body_markdown, ErrorMessages::Clean.call(e.message))
    throw :abort
  end

  def end_time_after_start_time
    return if end_time.blank? || start_time.blank?

    return unless end_time < start_time

    errors.add(:end_time, "must be after the start time")
  end

  def format_youtube_stream_urls(video_id, app_domain)
    if ended?
      self.primary_stream_url = "https://www.youtube.com/embed/#{video_id}?autoplay=0"
      data.delete("chat_url") if self.class.youtube_live_chat_url?(data["chat_url"])
    else
      self.primary_stream_url = "https://www.youtube.com/embed/#{video_id}?autoplay=1"
      data["chat_url"] = "https://www.youtube.com/live_chat?v=#{video_id}&embed_domain=#{app_domain}"
    end
  end

  def format_stream_urls
    return if primary_stream_url.blank?

    app_domain = Settings::General.app_domain.split(":")[0]
    self.data ||= {}

    youtube_match = primary_stream_url.match(%r{(?:youtu\.be/|youtube\.com/(?:watch\?v=|embed/|live/|v/|shorts/))([a-zA-Z0-9_-]{11})}i) ||
      primary_stream_url.match(/[?&]v=([a-zA-Z0-9_-]{11})/i) ||
      primary_stream_url.match(/\A([a-zA-Z0-9_-]{11})\z/)

    if youtube_match
      format_youtube_stream_urls(youtube_match[1], app_domain)
    elsif primary_stream_url.match?(/twitch\.tv/i)
      channel_name = nil
      match = if primary_stream_url.include?("channel=")
                primary_stream_url.match(/channel=([a-zA-Z0-9_]+)/i)
              else
                primary_stream_url.match(%r{twitch\.tv/([a-zA-Z0-9_]+)}i)
              end
      channel_name = match[1] if match

      if channel_name && %w[videos clip clips directory].exclude?(channel_name.downcase)
        self.primary_stream_url = "https://player.twitch.tv/?channel=#{channel_name}&parent=#{app_domain}"
        self.data["chat_url"] = "https://www.twitch.tv/embed/#{channel_name}/chat?parent=#{app_domain}"
      end
    elsif primary_stream_url.match?(/streamyard\.com/i)
      begin
        uri = URI.parse(primary_stream_url)
        path_segments = uri.path.split("/").compact_blank
        if path_segments.any?
          streamyard_id = path_segments.last
          self.primary_stream_url = "https://streamyard.com/e/#{streamyard_id}"
        end
      rescue URI::InvalidURIError
        # ignore, allow the url to pass through as is if unparseable
      end
    end
  end

  def ensure_broadcast_billboards_and_workers
    return if no_broadcast?

    generator = case type_of
                when "live_stream"
                  Events::Billboards::LiveStream.new(self)
                when "takeover"
                  Events::Billboards::Takeover.new(self)
                else
                  return
                end

    prefix = takeover? ? "takeover" : "live_now"
    stream_hour = start_time.strftime("%H")
    base_name = "#{prefix}_#{Time.zone.now.strftime('%B').downcase}_#{Time.zone.now.strftime('%d')}_#{stream_hour}_#{Time.zone.now.strftime('%Y')}"

    custom_display_label = takeover? ? "#{Settings::Community.community_name} Takeovers" : "#{Settings::Community.community_name} Live Events"

    # Only process if it has a published state linking (though we generate them regardless)
    # Billboard templates
    home_feed_bb = billboards.find_or_initialize_by(placement_area: "feed_first")
    home_feed_bb.update!(
      name: "#{base_name}_feed",
      dismissal_sku: base_name,
      custom_display_label: custom_display_label,
      body_markdown: generator.feed_html,
      organization_id: organization_id,
      creator_id: user_id,
      color: "#18181A",
      render_mode: "raw",
      template: "authorship_box",
      approved: home_feed_bb.new_record? ? false : home_feed_bb.approved,
      published: true,
    )

    post_bottom_bb = billboards.find_or_initialize_by(placement_area: "post_fixed_bottom")
    post_bottom_attributes = {
      name: "#{base_name}_post",
      dismissal_sku: base_name,
      custom_display_label: custom_display_label,
      body_markdown: generator.post_html,
      organization_id: organization_id,
      creator_id: user_id,
      color: "#18181A",
      render_mode: "raw",
      template: "authorship_box",
      approved: post_bottom_bb.new_record? ? false : post_bottom_bb.approved,
      published: true
    }

    if live_stream?
      post_bottom_attributes[:special_behavior] = "persistent"
      post_bottom_attributes[:minimized_body_markdown] = generator.minimized_post_html
    end

    post_bottom_bb.update!(post_bottom_attributes)
  end

  def bust_upcoming_events_cache
    Rails.cache.delete("upcoming_elevated_events")
  end

  def bust_active_broadcast_events_cache
    self.class.bust_active_broadcast_events_cache
  end
end
