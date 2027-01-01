class Article < ApplicationRecord
  include LiquidEmbeddable
  include CloudinaryHelper
  include ActionView::Helpers
  include Reactable
  include Taggable
  include UserSubscriptionSourceable
  include PgSearch::Model
  include AlgoliaSearchable
  include WebpageTrackable
  include ActivityTrackable
  include ProcessedHtmlFinalizable
  include AiDisclosable

  acts_as_taggable_on :tags
  resourcify

  include StringAttributeCleaner.nullify_blanks_for(:canonical_url, on: :before_save)
  DEFAULT_FEED_PAGINATION_WINDOW_SIZE = 18

  # When we cache an entity, either {User} or {Organization}, these are the names of the attributes
  # we cache.
  #
  # @note I would prefer that this constant were in the {Article::CachedEntity} namespace, but it
  #       didn't work out well.  Further, since Organization doesn't really know about
  #       Articles::CachedEntity, I'd rather it not "peek" into a class for which it has no
  #       knowledge.
  #
  # @note [@jeremyf] I have added the profile_image attribute, even though that's not one of the
  #       Articles::CachedEntity attributes.  This is necessary to detect the change.
  #
  # @see Articles::CachedEntity caching strategy for entity attributes
  ATTRIBUTES_CACHED_FOR_RELATED_ENTITY = %i[name profile_image profile_image_url slug username].freeze

  # admin_update was added as a hack to bypass published_at validation when admin is updating
  # TODO: [@lightalloy] remove published_at validation from the model and
  # move it to the services where the create/update takes place to avoid using hacks
  attr_accessor :publish_under_org, :admin_update, :skip_autovomits
  attr_writer :series, :labels
  attr_accessor :body_url

  delegate :name, to: :user, prefix: true
  delegate :username, to: :user, prefix: true

  # touch: true was removed because when an article is updated, the associated collection
  # is touched along with all its articles(including this one). This causes eventually a deadlock.
  belongs_to :collection, optional: true
  belongs_to :event, optional: true

  belongs_to :organization, optional: true
  belongs_to :user
  belongs_to :subforem, optional: true

  belongs_to :favorited_by_user, class_name: "User", optional: true

  counter_culture :user
  counter_culture :organization

  # The date that we began limiting the number of user mentions in an article.
  MAX_USER_MENTION_LIVE_AT = Time.utc(2021, 4, 7).freeze
  # all BIDI control marks (a part of them are expected to be removed during #normalize_title, but still)
  BIDI_CONTROL_CHARACTERS = /[\u061C\u200E\u200F\u202a-\u202e\u2066-\u2069]/

  MAX_TAG_LIST_SIZE = 4

  # Hosts a user may link as a cover video via `video_source_url`. Used by the
  # web and API controllers' param whitelists; mirrored on the frontend in
  # app/javascript/article-form/components/CoverVideoLink.jsx.
  LINKED_VIDEO_SOURCE_PATTERNS = [
    %r{\Ahttps?://(www\.)?(youtube\.com/watch\?v=|youtu\.be/)},
    %r{\Ahttps?://player\.mux\.com/},
    %r{\Ahttps?://(www\.)?twitch\.tv/videos/},
  ].freeze

  # Fields embedded in Published/CoAuthor notifications (see Notifications.article_data).
  # crossposted_at feeds readable_publish_date via displayable_published_at.
  NOTIFICATION_DATA_ATTRIBUTES = %w[title path cached_tag_list published_at crossposted_at reading_time
                                    user_id organization_id].freeze

  # Author-visible edits, for the article_updated CDP event. Rows churn on score
  # recalcs, counter caches and last_comment_at. Mirrors User::SYNC_TRIGGER_KEYS.
  TRACKABLE_UPDATE_KEYS = %w[
    title body_markdown cached_tag_list main_image description canonical_url
    edited_at collection_id subforem_id
  ].freeze

  EMBED_CARD_CHANGE_ATTRIBUTES = %w[
    title user_id organization_id published cached_tag_list published_at main_image reading_time
  ].freeze
  EMBED_MEMBERSHIP_CHANGE_ATTRIBUTES = %w[
    published organization_id cached_tag_list published_at
  ].freeze

  # Filter out anything that isn't a word, space, punctuation mark,
  # recognized emoji, and other auxiliary marks.
  # See: https://github.com/forem/forem/pull/16787#issuecomment-1062044359
  #
  # NOTE: try not to use hyphen (- U+002D) in comments inside regex,
  # otherwise it may break parser randomly.
  # Use underscore or Unicode hyphen (‐ U+2010) instead.
  # rubocop:disable Lint/DuplicateRegexpCharacterClassElement
  TITLE_CHARACTERS_ALLOWED = /[^
    [:word:]
    [:space:]
    [:punct:]
    \p{Sc}        # All currency symbols
    \u00a9        # Copyright symbol
    \u00ae        # Registered trademark symbol
    \u061c        # BIDI: Arabic letter mark
    \u180e        # Mongolian vowel separator
    \u200c        # Zero‐width non‐joiner, for complex scripts
    \u200d        # Zero-width joiner, for multipart emojis such as family
    \u200e-\u200f # BIDI: LTR and RTL mark (standalone)
    \u202c-\u202e # BIDI: POP, LTR, and RTL override
    \u2066-\u2069 # BIDI: LTR, RTL, FSI, and POP isolate
    \u20e3        # Combining enclosing keycap
    \u2122        # Trademark symbol
    \u2139        # Information symbol
    \u2194-\u2199 # Arrow symbols
    \u21a9-\u21aa # More arrows
    \u231a        # Watch emoji
    \u231b        # Hourglass emoji
    \u2328        # Keyboard emoji
    \u23cf        # Eject symbol
    \u23e9-\u23f3 # Various VCR‐actions emoji and clocks
    \u23f8-\u23fa # More VCR emoji
    \u24c2        # Blue circle with a white M in it
    \u25aa        # Black box
    \u25ab        # White box
    \u25b6        # VCR‐style play emoji
    \u25c0        # VCR‐style play backwards emoji
    \u25fb-\u25fe # More black and white squares
    \u2600-\u273f # Weather, zodiac, coffee, hazmat, cards, music, other misc emoji
    \u2744        # Snowflake emoji
    \u2747        # Sparkle emoji
    \u274c        # Cross mark
    \u274e        # Cross mark box
    \u2753-\u2755 # Big red and white ? emoji, big white ! emoji
    \u2757        # Big red ! emoji
    \u2763-\u2764 # Heart ! and heart emoji
    \u2795-\u2797 # Math operator emoji
    \u27a1        # Right arrow
    \u27b0        # One loop
    \u27bf        # Two loops
    \u2934        # Curved arrow pointing up to the right
    \u2935        # Curved arrow pointing down to the right
    \u2b00-\u2bff # More arrows, geometric shapes
    \u3030        # Squiggly line
    \u303d        # Either a line chart plummeting or the letter M, not sure
    \u3297        # Circled Ideograph Congratulation
    \u3299        # Circled Ideograph Secret
    \u{1f000}-\u{1ffff} # More common emoji
  ]+/m
  # rubocop:enable Lint/DuplicateRegexpCharacterClassElement

  def self.unique_url_error
    I18n.t("models.article.unique_url", email: ForemInstance.contact_email)
  end

  # Whether a user-submitted `video_source_url` may be mass-assigned.
  # A blank value is allowed so the cover video can be removed.
  def self.permitted_video_source_url?(url)
    return true if url.blank?

    LINKED_VIDEO_SOURCE_PATTERNS.any? { |pattern| url.to_s.match?(pattern) }
  end

  enum :type_of, {
    full_post: 0,
    status: 1,
    fullscreen_embed: 2
  }

  # How the article was first created; later edits don't change it. Nil when unknown: articles that
  # predate the column, or created by the system (e.g. scheduled automations).
  enum :created_via, {
    web: 0,
    api: 1, # personal API key
    delegated_access: 2, # app acting for the user with a delegated bearer token
    feed: 3
  }, prefix: true

  # Feed cards only render processed_html for status (quickie) posts; avoid detoasting
  # full_post/fullscreen_embed HTML payloads on every feed query while preserving the attribute.
  STATUS_PROCESSED_HTML_SELECT = Arel.sql(
    "CASE WHEN articles.type_of = #{type_ofs[:status]} THEN articles.processed_html END AS processed_html",
  )

  enum :automod_label, {
    no_moderation_label: 0,
    clear_and_obvious_spam: 1,
    likely_spam: 2,
    clear_and_obvious_low_quality: 3,
    likely_low_quality: 4,
    clear_and_obvious_harmful: 5,
    likely_harmful: 6,
    clear_and_obvious_inciting: 7,
    likely_inciting: 8,
    ok_but_offtopic_for_subforem: 9,
    okay_and_on_topic: 10,
    very_good_but_offtopic_for_subforem: 11,
    very_good_and_on_topic: 12,
    great_and_on_topic: 13,
    great_but_off_topic_for_subforem: 14
  }

  AUTOMOD_SCORE_ADJUSTMENTS = {
    no_moderation_label: 0,
    clear_and_obvious_spam: -10,
    likely_spam: -5,
    clear_and_obvious_low_quality: -5,
    likely_low_quality: -2,
    clear_and_obvious_harmful: -10,
    likely_harmful: -10,
    clear_and_obvious_inciting: -10,
    likely_inciting: -10,
    ok_but_offtopic_for_subforem: 0,
    okay_and_on_topic: 3,
    very_good_but_offtopic_for_subforem: 3,
    very_good_and_on_topic: 15,
    great_and_on_topic: 20,
    great_but_off_topic_for_subforem: 5
  }

  has_one :discussion_lock, dependent: :delete
  has_many :article_notices, inverse_of: :article, dependent: :delete_all

  has_many :mentions, as: :mentionable, inverse_of: :mentionable, dependent: :delete_all
  has_many :organization_references, class_name: "ArticleOrganizationReference", inverse_of: :article,
                                     dependent: :delete_all
  has_many :co_author_invitations, dependent: :destroy
  has_many :comments, as: :commentable, inverse_of: :commentable, dependent: :nullify
  has_many :context_notifications, as: :context, inverse_of: :context, dependent: :delete_all
  has_many :ai_audits, as: :affected_content, dependent: :nullify
  has_many :context_notifications_published, -> { where(context_notifications_published: { action: "Published" }) },
           as: :context, inverse_of: :context, class_name: "ContextNotification"
  has_many :feed_events, dependent: :delete_all
  has_many :notification_subscriptions, as: :notifiable, inverse_of: :notifiable, dependent: :delete_all
  has_many :notifications, as: :notifiable, inverse_of: :notifiable, dependent: :delete_all
  has_many :page_views, dependent: :delete_all
  has_one :article_activity, dependent: :delete
  # `dependent: :destroy` because in Poll we cascade the deletes of
  #     the poll votes, options, and skips.
  has_many :polls, dependent: :destroy
  has_many :profile_pins, as: :pinnable, inverse_of: :pinnable, dependent: :delete_all
  has_many :user_profile_pins, -> { where(profile_type: "User") }, as: :pinnable, inverse_of: :pinnable,
                                                                     class_name: "ProfilePin"
  # `dependent: :destroy` because in RatingVote we're relying on
  #     counter_culture to do some additional tallies
  has_many :rating_votes, dependent: :destroy
  has_many :tag_adjustments
  has_many :context_notes, dependent: :delete_all
  accepts_nested_attributes_for :context_notes

  has_many :trend_memberships, dependent: :destroy
  has_many :trends, through: :trend_memberships

  has_many :concept_memberships, as: :record, dependent: :destroy
  has_many :concepts, through: :concept_memberships

  has_many :top_comments,
           lambda {
             where(comments: { score: 11.. }, ancestry: nil, hidden_by_commentable_user: false, deleted: false)
               .order("comments.score" => :desc)
           },
           as: :commentable,
           inverse_of: :commentable,
           class_name: "Comment"

  has_many :more_inclusive_top_comments,
           lambda {
             where(comments: { score: 5.. }, ancestry: nil, hidden_by_commentable_user: false, deleted: false)
               .order("comments.score" => :desc)
           },
           as: :commentable,
           inverse_of: :commentable,
           class_name: "Comment"

  has_many :recent_good_comments,
           lambda {
             where(comments: { score: 8.. }, ancestry: nil, hidden_by_commentable_user: false, deleted: false)
               .order("comments.created_at" => :desc)
           },
           as: :commentable,
           inverse_of: :commentable,
           class_name: "Comment"

  has_many :more_inclusive_recent_good_comments,
           lambda {
             where(comments: { score: 5.. }, ancestry: nil, hidden_by_commentable_user: false, deleted: false)
               .order("comments.created_at" => :desc)
           },
           as: :commentable,
           inverse_of: :commentable,
           class_name: "Comment"

  has_many :most_inclusive_recent_good_comments,
           lambda {
             where(comments: { score: 3.. }, ancestry: nil, hidden_by_commentable_user: false, deleted: false)
               .order("comments.created_at" => :desc)
           },
           as: :commentable,
           inverse_of: :commentable,
           class_name: "Comment"

  validates :body_markdown, bytesize: {
    maximum: 800.kilobytes,
    too_long: proc { I18n.t("models.article.is_too_long") }
  }
  validates :body_markdown, length: { minimum: 0, allow_nil: false }
  validates :cached_tag_list, length: { maximum: 126 }
  validates :canonical_url,
            uniqueness: { allow_nil: true, scope: :published, message: unique_url_error },
            if: :published?
  validates :canonical_url, url: { allow_blank: true, no_local: true, schemes: %w[https http] }
  validates :comments_count, presence: true
  validates :feed_source_url,
            uniqueness: { allow_nil: true, scope: :published, message: unique_url_error },
            if: :published?
  validates :feed_source_url, url: { allow_blank: true, no_local: true, schemes: %w[https http] }
  validates :main_image, url: { allow_blank: true, schemes: %w[https http] }
  validates :main_image_background_hex_color, format: /\A#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{3})\z/
  validates :positive_reactions_count, presence: true
  validates :previous_public_reactions_count, presence: true, numericality: { greater_than_or_equal_to: 0 }
  validates :public_reactions_count, presence: true, numericality: { greater_than_or_equal_to: 0 }
  validates :rating_votes_count, presence: true
  validates :reactions_count, presence: true
  validates :slug, presence: { if: :published? }, format: /\A[0-9a-z\-_]*\z/
  validates :slug, uniqueness: { scope: :user_id }
  validates :user_subscriptions_count, presence: true
  validates :video, url: { allow_blank: true, schemes: %w[https http] }
  validates :video_closed_caption_track_url, url: { allow_blank: true, schemes: ["https"] }
  validates :video_source_url, url: { allow_blank: true, schemes: ["https"] }
  validates :video_source_url, url: { allow_blank: true, schemes: ["https"] }
  validates :video_state, inclusion: { in: %w[PROGRESSING COMPLETED] }, allow_nil: true
  validates :video_thumbnail_url, url: { allow_blank: true, schemes: %w[https http] }
  validates :clickbait_score, numericality: { greater_than_or_equal_to: 0.0, less_than_or_equal_to: 1.0 }
  validates :compellingness_score, numericality: { greater_than_or_equal_to: 0.0, less_than_or_equal_to: 1.0 }
  validates :max_score, numericality: { greater_than_or_equal_to: 0 }
  validates :baseline_score, numericality: { greater_than_or_equal_to: 0 }
  validate :future_or_current_published_at, on: :create
  validate :correct_published_at?, on: :update, unless: :admin_update

  validate :title_length_based_on_type_of
  validate :title_unique_for_user_past_five_minutes
  validate :restrict_attributes_with_status_types
  validate :restrict_type_based_on_role
  validate :canonical_url_must_not_have_spaces
  validate :validate_collection_permission
  validate :validate_event_assignment, if: :validating_event_assignment?
  validate :validate_tag
  validate :validate_video
  validate :user_mentions_in_markdown
  validate :validate_co_authors, unless: -> { co_author_ids.blank? }
  validate :validate_co_authors_must_not_be_the_same, unless: -> { co_author_ids.blank? }
  validate :validate_co_authors_exist, unless: -> { co_author_ids.blank? }
  validate :validate_co_authors_belong_to_organization,
           unless: -> { co_author_ids.blank? || organization_id.blank? }
  validate :validate_hidden_billboard_locations, if: :will_save_change_to_hidden_billboard_locations?
  validate :marked_as_spam_cannot_be_published, if: -> { published && marked_as_spam? }

  before_validation :extract_url_from_status_title, if: :status?
  before_validation :set_markdown_from_body_url, if: :body_url?
  before_validation :add_urls_from_title_to_body, if: :should_add_urls_from_title?
  before_validation :evaluate_markdown, :create_slug, :set_published_date
  before_validation :normalize_title
  before_validation :replace_blank_title_for_status
  before_validation :remove_prohibited_unicode_characters
  before_validation :remove_invalid_published_at
  before_validation :generate_video_embed_url
  before_validation :set_default_subforem_id
  before_save :set_cached_entities
  before_save :set_all_dates

  before_save :calculate_base_scores
  before_save :fetch_video_duration
  before_save :set_caches
  before_save :detect_language
  before_save :reserve_hourly_mention_capacity
  before_create :create_password
  after_update :remove_uncredited_co_author_invitations, if: :saved_change_to_co_author_ids?
  after_update :withdraw_pending_co_author_invitations, if: lambda {
    saved_change_to_organization_id? && organization_id.present?
  }
  after_update :remove_stale_organization_notices, if: lambda {
    saved_change_to_organization_id? && organization_id_before_last_save.present? && article_notices_count.positive?
  }
  after_update :refresh_co_author_invitation_notifications, if: lambda {
    saved_change_to_title? || saved_change_to_path? || saved_change_to_published?
  }
  before_destroy :before_destroy_actions, prepend: true

  after_save :commit_hourly_mention_reservation
  after_save :create_conditional_autovomits
  after_save :bust_cache
  after_save :collection_cleanup
  after_save :generate_social_image
  after_save :generate_context_notes
  after_rollback :release_hourly_mention_reservation

  after_update_commit :notify_co_author_changes, if: proc { |article|
    article.published? && article.saved_change_to_co_author_ids?
  }

  # Notifications embed these fields (see Notifications.article_data and user/organization data),
  # so refresh them only when one changes, not on every touch (e.g. last_comment_at on each comment).
  after_update_commit :update_notifications, if: proc { |article|
    article.saved_changes.keys.intersect?(NOTIFICATION_DATA_ATTRIBUTES) && article.notifications.any?
  }
  after_update_commit :update_notification_subscriptions, if: proc { |article|
    article.saved_change_to_user_id?
  }
  after_update_commit :remove_stale_organization_pin, if: proc { |article|
    article.saved_change_to_organization_id?
  }

  begin
    has_neighbors :semantic_embedding if column_names.include?("semantic_embedding")
  rescue StandardError
    # db not available yet
  end

  after_commit :enqueue_generate_embedding,
               on: %i[create update],
               if: -> { published? && Ai::Base::DEFAULT_KEY.present? }

  after_commit :async_score_calc, :touch_collection, :enrich_image_attributes, :detect_code_block_languages,
               on: %i[create update]
  after_commit :schedule_cache_bust, on: %i[create update], if: -> { published? && scheduled? }

  after_commit :update_dependent_embeds_if_needed, on: %i[create update destroy]

  after_commit :sync_organization_references, on: %i[create update]

  after_update_commit :regenerate_summary_if_content_changed

  after_commit :recompile_organization_pages, on: %i[create update destroy]
  after_commit :purge_previous_event_cache, on: :update, if: :saved_change_to_event_id?

  after_save :cleanup_memberships_if_unpublished,
             if: -> { saved_change_to_published? && published_before_last_save && !published? }

  # The trigger `update_reading_list_document` is used to keep the `articles.reading_list_document` column updated.
  #
  # Its body is inserted in a PostgreSQL trigger function and that joins the columns values
  # needed to search documents in the context of a "reading list".
  #
  # Please refer to https://github.com/jenseng/hair_trigger#usage in case you want to change or update the trigger.
  #
  # Additional information on how triggers work can be found in
  # => https://www.postgresql.org/docs/11/trigger-definition.html
  # => https://www.cybertec-postgresql.com/en/postgresql-how-to-write-a-trigger/
  #
  # Adapted from https://dba.stackexchange.com/a/289361/226575
  trigger
    .name(:update_reading_list_document).before(:insert, :update).for_each(:row)
    .declare("l_org_vector tsvector; l_user_vector tsvector") do
    <<~SQL
      NEW.reading_list_document :=
        setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.title, ''))), 'A') ||
        setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.cached_tag_list, ''))), 'B') ||
        setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.body_markdown, ''))), 'C') ||
        setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.cached_user_name, ''))), 'D') ||
        setweight(to_tsvector('simple'::regconfig, unaccent(coalesce(NEW.cached_user_username, ''))), 'D') ||
        setweight(to_tsvector('simple'::regconfig,
          unaccent(
            coalesce(
              array_to_string(
                -- cached_organization is serialized to the DB as a YAML string, we extract only the name attribute
                regexp_match(NEW.cached_organization, 'name: (.*)$', 'n'),
                ' '
              ),
              ''
            )
          )
        ), 'D');
    SQL
  end

  # @todo Enforce the serialization class (e.g., Articles::CachedEntity)
  # @see https://api.rubyonrails.org/classes/ActiveRecord/AttributeMethods/Serialization/ClassMethods.html#method-i-serialize
  serialize :cached_user, coder: YAML

  # @todo Enforce the serialization class (e.g., Articles::CachedEntity)
  # @see https://api.rubyonrails.org/classes/ActiveRecord/AttributeMethods/Serialization/ClassMethods.html#method-i-serialize
  serialize :cached_organization, coder: YAML

  DISALLOWED_TSQUERY_CHARACTERS = /['?\\:‘’ʻʼ"\u0000]/
  MAX_SEARCH_TSQUERY_TERMS = 10
  MIN_PREFIX_SEARCH_TERM_LENGTH = 3
  # Common English stopwords that appear in nearly every article's `'simple'` tsvector.
  # In multi-word queries, stripping these (unless the query is all stopwords) avoids
  # intersecting huge low-selectivity GIN posting trees on `reading_list_document`.
  SEARCH_STOPWORDS = Set.new(
    %w[
      a about an and are as at be but by can do for from had has have how i if
      in into is it its my no not of on or our out so than that the their them
      then there these they this to up was we were what when where which who
      why will with would you your
    ],
  ).freeze

  # TODO: [@rhymes] Rename the article column and the trigger name.
  # What was initially meant just for the reading list (filtered using the `reactions` table),
  # is also used for the article search page.
  # The name of the `tsvector` column and its related trigger should be adapted.
  #
  # NOTE: We build the full-text query directly instead of using `pg_search_scope` because:
  # 1. `pg_search` wraps each term in SQL `unaccent(...)` (which is `STABLE`), preventing
  #    PostgreSQL from constant-folding the `tsquery` and inspecting `pg_statistic` lexeme
  #    frequencies. Pre-unaccenting in Ruby produces a single `IMMUTABLE` `to_tsquery` call.
  # 2. Prefix wildcards (`:*`) force PostgreSQL GIN (`startScanEntry` -> `collectMatchBitmap`)
  #    to scan every matching dictionary entry and materialize a combined TIDBitmap upfront
  #    before intersecting terms, which overflows `work_mem` into lossy heap rechecks (`pg_toast`
  #    decompression) on multi-word queries. We only use `:*` on single-token searches with
  #    at least 3 alphanumeric characters.
  # 3. Splitting on non-alphanumeric characters prevents `to_tsquery` from turning hyphenated,
  #    underscored, or plus-separated tokens (e.g. `OPENAI_API_KEY`, `bevy-where-was-i`) into
  #    `<->` phrase operators, which GIN cannot verify without lossy heap rechecks.
  # 4. Avoiding `pg_search`'s `INNER JOIN (SELECT id, ts_rank(...) FROM articles)` self-join
  #    lets callers that `.reorder(...)`, `.count`, or `.exists?` skip de-TOASTing
  #    `reading_list_document` for `ts_rank`.
  scope :search_articles, lambda { |term|
    tsquery_sql = sanitize_search_articles_tsquery(term)
    return none if tsquery_sql.nil?

    where("articles.reading_list_document @@ #{tsquery_sql}")
      .order(Arel.sql("ts_rank(articles.reading_list_document, #{tsquery_sql}, 0) DESC, articles.id ASC"))
  }

  def self.sanitize_search_articles_tsquery(term)
    normalized = Unaccent.unaccent(term.to_s)
      .downcase
      .gsub(DISALLOWED_TSQUERY_CHARACTERS, " ")

    raw_tokens = normalized
      .scan(/[[:alnum:]]+/)
      .uniq

    return if raw_tokens.empty?

    tokens = if raw_tokens.many?
               non_stopwords = raw_tokens.reject { |token| SEARCH_STOPWORDS.include?(token) }
               (non_stopwords.presence || raw_tokens).first(MAX_SEARCH_TSQUERY_TERMS)
             else
               raw_tokens
             end

    use_prefix = raw_tokens.one? && tokens.first.length >= MIN_PREFIX_SEARCH_TERM_LENGTH
    query_expression = tokens.map do |token|
      prefix_suffix = use_prefix ? ":*" : ""
      "' #{token} '#{prefix_suffix}"
    end.join(" & ")

    sanitize_sql_array(["to_tsquery('simple'::regconfig, ?)", query_expression])
  end

  # [@jgaskins] We use an index on `published`, but since it's a boolean value
  #   the Postgres query planner often skips it due to lack of diversity of the
  #   data in the column. However, since `published_at` is a *very* diverse
  #   column and can scope down the result set significantly, the query planner
  #   can make heavy use of it.
  scope :published, lambda {
    where(published: true)
      .where("published_at <= ?", Time.current)
  }
  scope :ever_published, lambda {
    where("published_at <= ?", Time.current)
      .where(
        "published = true OR nth_published_by_author > 0 OR " \
        "page_views_count > 0 OR reactions_count > 0 OR comments_count > 0",
      )
  }
  scope :unpublished, -> { where(published: false) }

  scope :full_posts, -> { where(type_of: :full_post) }
  scope :statuses, -> { where(type_of: :status) }
  scope :fullscreen_embeds, -> { where(type_of: :fullscreen_embed) }

  scope :not_authored_by, ->(user_id) { where.not(user_id: user_id) }

  # [@jeremyf] For approved articles is there always an assumption of
  #            published?  Regardless, the scope helps us deal with
  #            that in the future.
  scope :approved, -> { where(approved: true) }

  scope :favorited, -> { where.not(favorited_by_user_id: nil) }

  def favorited?
    favorited_by_user_id.present?
  end

  # Returns the associated event only when it is publicly visible as connected
  # (published, allows articles, and has started). Admins may pre-tag an article
  # before start_time, but it must not appear connected beforehand.
  def visible_event(at = Time.current)
    return if event_id.blank?
    return unless event&.published? && event.articles_visible?(at)

    event
  end

  def event_visible?(at = Time.current)
    visible_event(at).present?
  end

  scope :from_subforem, lambda { |subforem_id = nil|
    return where(nil) if Subforem.disabled_by_env?

    subforem_id ||= RequestStore.store[:subforem_id]
    default_subforem_id = RequestStore.store[:default_subforem_id]
    if subforem_id.nil? && default_subforem_id.nil? && Subforem.cached_default_id.nil?
      where(nil)
    elsif subforem_id.present? && subforem_id == RequestStore.store[:root_subforem_id]
      # Includes articles with no subforem or subforem_id in Subforem.cached_discoverable_ids
      where("articles.subforem_id IN (?) OR articles.subforem_id IS NULL", [nil] + Subforem.cached_discoverable_ids)
    elsif [0, default_subforem_id].include?(subforem_id.to_i)
      where("articles.subforem_id IN (?) OR articles.subforem_id IS NULL", [nil, subforem_id, default_subforem_id.to_i])
    else
      # where(subforem_id: subforem_id)
      where("articles.subforem_id = ?", subforem_id)
    end
  }

  scope :admin_published_with, lambda { |tag_name|
    published
      .where(user_id: User.with_role(:super_admin)
                          .union(User.with_role(:admin))
                          .union(id: [Settings::Community.staff_user_id,
                                      Settings::General.mascot_user_id].compact)
                          .select(:id)).order(published_at: :desc).cached_tagged_with(tag_name)
  }

  def self.cached_admin_published_with(tag_name, subforem_id: nil, expires_in: 1.hour)
    effective_subforem_id = subforem_id unless Subforem.disabled_by_env?
    cache_key = [
      "admin-published-with",
      tag_name,
      effective_subforem_id || "all",
    ].join(":")

    Rails.cache.fetch(cache_key, expires_in: expires_in) do
      scope = effective_subforem_id ? from_subforem(effective_subforem_id) : all
      scope.admin_published_with(tag_name).first
    end
  end

  def self.bust_cached_admin_published_with(tag_name, subforem_id: nil)
    cache_key = [
      "admin-published-with",
      tag_name,
      subforem_id || "all",
    ].join(":")
    Rails.cache.delete(cache_key)
  end

  after_commit :bust_cached_admin_welcome_thread, on: %i[create update]

  scope :user_published_with, lambda { |user_id, tag_name|
    published
      .where(user_id: user_id)
      .order(published_at: :desc)
      .cached_tagged_with(tag_name)
  }

  scope :active_help, lambda {
    stories = published.cached_tagged_with("help").order(created_at: :desc)
    minimum_score = Settings::UserExperience.home_feed_minimum_score

    stories.where(published_at: 12.hours.ago.., comments_count: ..5, score: minimum_score..).presence || stories
  }

  scope :limited_column_select, lambda {
    select(:path, :title, :id, :published,
           :comments_count, :public_reactions_count, :cached_tag_list,
           :main_image, :main_image_background_hex_color, :updated_at, :slug,
           :video, :user_id, :organization_id, :video_source_url, :video_code,
           :video_thumbnail_url, :video_closed_caption_track_url,
           :experience_level_rating, :experience_level_rating_distribution, :cached_user, :cached_organization,
           :published_at, :crossposted_at, :description, :reading_time, :video_duration_in_seconds, :score,
           :last_comment_at, :main_image_height, :type_of, :edited_at, STATUS_PROCESSED_HTML_SELECT, :subforem_id,
           :favorited_by_user_id, :ai_disclosure_level)
  }

  scope :minimal_feed_column_select, lambda {
    select(:path, :title, :id, :published,
           :comments_count, :public_reactions_count, :cached_tag_list,
           :main_image, :main_image_background_hex_color, :updated_at, :slug,
           :video, :user_id, :organization_id, :video_source_url, :video_code,
           :video_thumbnail_url, :video_closed_caption_track_url,
           :experience_level_rating, :experience_level_rating_distribution, :cached_user, :cached_organization,
           :published_at, :crossposted_at, :description, :reading_time, :video_duration_in_seconds, :score,
           :last_comment_at, :main_image_height, :type_of, :edited_at, :subforem_id,
           :favorited_by_user_id, :ai_disclosure_level)
  }

  scope :limited_columns_internal_select, lambda {
    select(:path, :title, :id, :featured, :approved, :published,
           :comments_count, :public_reactions_count, :cached_tag_list,
           :main_image, :main_image_background_hex_color, :updated_at, :max_score, :baseline_score,
           :video, :user_id, :organization_id, :video_source_url, :video_code,
           :video_thumbnail_url, :video_closed_caption_track_url, :social_image,
           :published_from_feed, :crossposted_at, :published_at, :created_at, :edited_at,
           :body_markdown, :email_digest_eligible, :processed_html, :co_author_ids, :score, :type_of,
           :favorited_by_user_id, :ai_disclosure_level)
  }

  scope :sorting, lambda { |value|
    value ||= "creation-desc"
    kind, dir = value.split("-")

    dir = "desc" unless %w[asc desc].include?(dir)

    case kind
    when "creation"
      order(created_at: dir)
    when "views"
      order(page_views_count: dir)
    when "reactions"
      order(public_reactions_count: dir)
    when "comments"
      order(comments_count: dir)
    when "published"
      # NOTE: For recently published, we further filter to only published posts
      order(published_at: dir).published
    else
      order(created_at: dir)
    end
  }

  # @note This includes the `featured` and `favorited` scopes, which allows
  #       featured and community favorite (gemmed) articles to bypass the
  #       home feed minimum score threshold.
  scope :with_at_least_home_feed_minimum_score, lambda {
    featured.or(favorited).or(
      where(score: Settings::UserExperience.home_feed_minimum_score..),
    )
  }

  scope :featured, -> { where(featured: true) }

  scope :feed, lambda {
                 published
                   .select(
                     :id, :published_at, :processed_html, :user_id, :organization_id, :title, :path, :cached_tag_list, :slug
                   )
               }

  def cached_tag_list_array
    (cached_tag_list || "").split(", ")
  end

  scope :with_video, lambda {
                       published
                         .where("articles.video > ''")
                         .where("articles.score > ?", -4)
                     }

  scope :eager_load_serialized_data, -> { includes(:user, :organization, :tags) }

  scope :above_average, lambda {
    order(:score).where(score: average_score.ceil..)
  }

  scope :followed_by, lambda { |user|
    where(<<~SQL.squish, user_id: user.id)
      EXISTS (
        SELECT 1
        FROM follows AS f
        WHERE f.follower_id = :user_id
          AND f.follower_type = 'User'
          AND f.blocked = FALSE
          AND (
                (f.followable_type = 'User'         AND f.followable_id = articles.user_id)
             OR (f.followable_type = 'Organization' AND f.followable_id = articles.organization_id)
          )
      )
    SQL
  }

  def self.average_score
    Rails.cache.fetch("article_average_score", expires_in: 1.day) do
      unscoped { where(score: 0..).average(:score) } || 0.0
    end
  end

  def self.seo_boostable(tag = nil, time_ago = 18.days.ago, limit: 20)
    # Time ago sometimes returns this phrase instead of a date
    time_ago = 5.days.ago if time_ago == "latest"

    # Time ago sometimes is given as nil and should then be the default. I know, sloppy.
    time_ago = 75.days.ago if time_ago.nil?

    relation = Article.published.from_subforem
      .order(organic_page_views_past_month_count: :desc)
      .where("score > ?", 8)
      .where("published_at > ?", time_ago)
      .limit(limit)

    fields = %i[path title comments_count created_at]
    if tag
      relation.cached_tagged_with(tag).pluck(*fields)
    else
      relation.pluck(*fields)
    end
  end

  def self.search_optimized(tag = nil)
    relation = Article.published.from_subforem
      .order(updated_at: :desc)
      .where.not(search_optimized_title_preamble: nil)
      .limit(20)

    fields = %i[path search_optimized_title_preamble comments_count created_at]
    if tag
      relation.cached_tagged_with(tag).pluck(*fields)
    else
      relation.pluck(*fields)
    end
  end

  def scheduled?
    published_at? && published_at.future?
  end

  def ever_published?
    return false unless published_at? && !scheduled?

    published? || nth_published_by_author.to_i.positive? ||
      page_views_count.to_i.positive? || reactions_count.to_i.positive? || comments_count.to_i.positive?
  end

  def search_id
    "article_#{id}"
  end

  def processed_description
    if body_text.present?
      body_text
        .truncate(104, separator: " ")
        .tr("\n", " ")
        .strip
    else
      I18n.t("models.article.a_post_by", user_name: user.name)
    end
  end

  def title_finalized
    return title unless title.present?

    safe_title = title.gsub("<", "&lt;").gsub(">", "&gt;")
    ForemNative.quickie_title_html(safe_title)&.html_safe || legacy_title_finalized(safe_title)
  end

  # Handles the titles ForemNative declines (non-UTF-8 or invalid strings).
  def legacy_title_finalized(source_title = title.to_s.gsub("<", "&lt;").gsub(">", "&gt;"))
    # First handle line breaks and paragraphs
    processed_title = source_title.dup

    # Convert double line breaks to paragraph breaks (with optional whitespace)
    processed_title.gsub!(/\n\s*\n/, "</p><p class=\"quickie-paragraph\">")

    # Convert single line breaks to <br> tags
    processed_title.gsub!("\n", "<br>")

    # Wrap the entire content in paragraph tags if we have any breaks
    if processed_title.include?("<br>") || processed_title.include?("</p><p")
      processed_title = "<p class=\"quickie-paragraph\">#{processed_title}</p>"
      # Clean up any empty paragraphs that might have been created
      processed_title.gsub!("<p class=\"quickie-paragraph\"></p>", "")
      processed_title.gsub!(%r{<p class="quickie-paragraph">\s*</p>}, "")
      # Strip leading/trailing whitespace from paragraph content
      processed_title.gsub!(/<p class="quickie-paragraph">\s+/, "<p class=\"quickie-paragraph\">")
      processed_title.gsub!(%r{\s+</p>}, "</p>")
    end

    # Regex to match URLs in the title
    url_regex = %r{https?://[^\s<>"{}|\\^`\[\]]+}

    # Replace each URL with a truncated, styled version
    processed_title.gsub(url_regex) do |url|
      # Strip protocol and www
      clean_url = url.gsub(%r{^https?://}, "").gsub(/^www\./, "")

      # Remove trailing slash
      clean_url = clean_url.chomp("/")

      # Truncate if longer than 25 chars
      display_url = if clean_url.length > 25
                      "#{clean_url[0..21]}..."
                    else
                      clean_url
                    end

      # Return HTML with styled span
      "<span style=\"text-decoration: underline;\">#{display_url}</span>"
    end.html_safe
  end

  private :legacy_title_finalized

  def title_finalized_for_feed
    return title_finalized unless type_of == "status" && title.present?

    # Count total line breaks and paragraphs in the original title
    line_break_count = title.count("\n")

    # If we have 8 or more line breaks, truncate the title_finalized output
    if line_break_count >= 8
      truncate_title_for_feed
    else
      title_finalized
    end
  end

  def ai_disclosure_label
    case ai_disclosure_level
    when "some_ai"
      I18n.t("models.article.ai_disclosure.some_ai")
    when "fully_autonomous"
      I18n.t("models.article.ai_disclosure.fully_autonomous")
    when "no_ai"
      I18n.t("models.article.ai_disclosure.no_ai")
    else
      I18n.t("models.article.ai_disclosure.not_disclosed")
    end
  end

  def truncate_title_for_feed
    return title_finalized unless title.present?

    safe_title = title.gsub("<", "&lt;").gsub(">", "&gt;")
    ForemNative.quickie_title_html(safe_title, truncate_for_feed: true)&.html_safe ||
      legacy_truncate_title_for_feed(safe_title)
  end

  # Handles the titles ForemNative declines (non-UTF-8 or invalid strings).
  def legacy_truncate_title_for_feed(source_title = title.to_s.gsub("<", "&lt;").gsub(">", "&gt;"))
    # Split the title into lines to find a good truncation point
    lines = source_title.split("\n")

    # Take first 6 lines (leaving room for "read more" indicator)
    truncated_lines = lines.first(6)

    # Reconstruct the truncated title
    truncated_title = truncated_lines.join("\n")

    # Process the truncated title through the same logic as title_finalized
    processed_title = truncated_title.dup

    # Convert double line breaks to paragraph breaks (with optional whitespace)
    processed_title.gsub!(/\n\s*\n/, "</p><p class=\"quickie-paragraph\">")

    # Convert single line breaks to <br> tags
    processed_title.gsub!("\n", "<br>")

    # Wrap the entire content in paragraph tags if we have any breaks
    if processed_title.include?("<br>") || processed_title.include?("</p><p")
      processed_title = "<p class=\"quickie-paragraph\">#{processed_title}</p>"
      # Clean up any empty paragraphs that might have been created
      processed_title.gsub!("<p class=\"quickie-paragraph\"></p>", "")
      processed_title.gsub!(%r{<p class="quickie-paragraph">\s*</p>}, "")
      # Strip leading/trailing whitespace from paragraph content
      processed_title.gsub!(/<p class="quickie-paragraph">\s+/, "<p class=\"quickie-paragraph\">")
      processed_title.gsub!(%r{\s+</p>}, "</p>")
    end

    # Add "read more" indicator
    processed_title += '<span class="quickie-read-more">...read more</span>'

    # Handle URLs in the truncated content
    url_regex = %r{https?://[^\s<>"{}|\\^`\[\]]+}

    processed_title.gsub(url_regex) do |url|
      # Strip protocol and www
      clean_url = url.gsub(%r{^https?://}, "").gsub(/^www\./, "")

      # Remove trailing slash
      clean_url = clean_url.chomp("/")

      # Truncate if longer than 25 chars
      display_url = if clean_url.length > 25
                      "#{clean_url[0..21]}..."
                    else
                      clean_url
                    end

      # Return HTML with styled span
      "<span style=\"text-decoration: underline;\">#{display_url}</span>"
    end.html_safe
  end

  private :legacy_truncate_title_for_feed

  def flare_tag
    @flare_tag ||= FlareTag.new(self).tag_hash
  end

  def class_name
    self.class.name
  end

  def cloudinary_video_url
    return if video_thumbnail_url.blank?

    Images::Optimizer.call(video_thumbnail_url, width: 880, quality: 80)
  end

  def published_timestamp
    return "" unless published

    timestamp = displayable_published_at
    return "" unless timestamp

    timestamp.utc.iso8601
  end

  def main_image_background_hex_color
    self[:main_image_background_hex_color]
  end

  def body_preview
    return unless type_of == "status"
    return unless has_attribute?(:processed_html)
    return if processed_html.blank?

    processed_html_final
  end

  def readable_publish_date
    relevant_date = displayable_published_at
    return unless relevant_date

    if relevant_date.year == Time.current.year
      I18n.l(relevant_date, format: :short)
    elsif relevant_date
      I18n.l(relevant_date, format: :short_with_yy)
    end
  end

  def video_duration_in_minutes
    ForemNative.format_video_duration(video_duration_in_seconds) ||
      legacy_video_duration_in_minutes
  end

  def legacy_video_duration_in_minutes
    duration = ActiveSupport::Duration.build(video_duration_in_seconds.to_i).parts

    # add default hours and minutes for the substitutions below
    duration = duration.reverse_merge(seconds: 0, minutes: 0, hours: 0)

    minutes_and_seconds = format("%<minutes>02d:%<seconds>02d", duration)
    return minutes_and_seconds if duration[:hours] < 1

    "#{duration[:hours]}:#{minutes_and_seconds}"
  end
  private :legacy_video_duration_in_minutes

  def body_text
    # Sanitizing processed_html is slow on long posts and a single save asks for it
    # several times (description, language detection), so reuse it until the HTML changes.
    html = processed_html
    return @body_text if defined?(@body_text) && @body_text_html == html

    @body_text_html = html.dup
    @body_text = full_sanitize(html)[0..7000]
  end

  def touch_by_reaction
    async_score_calc
  end

  def comments_blob
    return "" if comments_count.zero?

    raw_markdown = comments.pluck(:body_markdown).join(" ")
    # The sanitizer strips tags and entity-encodes &, < and >; without those characters it is a no-op.
    return raw_markdown[0..2200] unless raw_markdown.match?(/[<>&]/)

    full_sanitize(raw_markdown)[0..2200]
  end

  def full_sanitize(html)
    ForemNative.full_sanitize(html) || ActionView::Base.full_sanitizer.sanitize(html)
  end

  private :full_sanitize

  # Request-local memo of comment trees loaded for this instance, keyed by query options, so
  # articles#show can share one tree between its JSON-LD and the rendered comment area.
  def comment_tree(limit:, order:, include_negative:)
    @comment_trees ||= {}
    @comment_trees[[limit, order, include_negative]] ||=
      Comments::Tree.for_commentable(self, limit: limit, order: order, include_negative: include_negative)
  end

  def loaded_comment_trees
    @comment_trees&.values || []
  end

  def url
    URL.article(self)
  end

  def username
    return organization.slug if organization

    user.username
  end

  def current_state_path
    published && !scheduled? ? "/#{username}/#{slug}" : "/#{username}/#{slug}?preview=#{password}"
  end

  def has_frontmatter?
    processed_content.has_front_matter?
  end

  def edited?
    edited_at.present?
  end

  def readable_edit_date
    return unless edited?

    if edited_at.year == Time.current.year
      I18n.l(edited_at, format: :short)
    else
      I18n.l(edited_at, format: :short_with_yy)
    end
  end

  def marked_as_spam?
    marked_as_spam_at.present?
  end

  def skip_indexing?
    # should the article be skipped indexed by crawlers?
    # true if unpublished, or spammy,
    # or low score, and not featured
    marked_as_spam? ||
      !published ||
      (score < Settings::UserExperience.index_minimum_score && !featured) ||
      published_at.to_i < Settings::UserExperience.index_minimum_date.to_i ||
      score < -1
  end

  def skip_indexing_reason
    return "marked_as_spam" if marked_as_spam?
    return "unpublished" unless published
    return "negative_score" if score < -1
    return "below_minimum_score" if score < Settings::UserExperience.index_minimum_score && !featured
    return "below_minimum_date" if published_at.to_i < Settings::UserExperience.index_minimum_date.to_i

    "indexed"
  end

  def displayable_published_at
    return published_at if has_attribute?(:published_at) && scheduled?

    (has_attribute?(:crossposted_at) ? crossposted_at.presence : nil) || published_at
  end

  def title_for_metadata
    return title unless type_of == "status" && title.present?

    ForemNative.title_for_metadata(title) || legacy_title_for_metadata
  end

  # Handles the titles ForemNative declines (non-UTF-8 encodings, String subclasses,
  # invalid byte sequences).
  def legacy_title_for_metadata
    # For quickies, return a clean single-line version of the title
    # Replace line breaks with spaces and normalize whitespace
    title.gsub(/\s*\n\s*/, " ").gsub(/\s+/, " ").strip
  end
  private :legacy_title_for_metadata

  def series
    # name of series article is part of
    collection&.slug
  end

  def all_series
    return [] unless user

    personal_series = user.collections.personal.non_empty.map do |collection|
      {
        slug: collection.slug,
        organization_id: nil,
        organization_name: nil,
        is_personal: true
      }
    end

    organization_series = Collection.non_empty.joins(organization: :organization_memberships)
      .where(organization_memberships: { user_id: user.id })
      .includes(:organization)
      .map do |collection|
        {
          slug: collection.slug,
          organization_id: collection.organization_id,
          organization_name: collection.organization.name,
          is_personal: false
        }
      end

    personal_series + organization_series
  end

  def update_score
    aggregates = score_aggregates
    inputs = update_score_inputs(aggregates)
    new_score, comment_score = ForemNative.article_update_score(inputs) || legacy_update_score_values(inputs)
    self.score = new_score

    article_score_changed = score_changed?
    score_changed_flag = article_score_changed || self.comment_score != comment_score

    update_columns(score: score,
                   privileged_users_reaction_points_sum: aggregates[:privileged_reaction_points],
                   comment_score: comment_score,
                   hotness_score: BlackBox.article_hotness_score(self))

    trigger_linked_domain_score_updates if score_changed_flag
    trigger_freeform_context_note_generation
    trigger_summary_generation
    trigger_semantic_embedding_generation if score_changed_flag
    return unless article_score_changed && published?

    Articles::UpdateDependentEmbedsWorker.schedule_for_score_change(
      id,
      organization_id: organization_id,
      cached_tag_list: cached_tag_list,
    )
  end

  # Gathers every aggregate `#update_score` needs in a single round-trip (it used to
  # take ten separate queries plus a pluck of every comment score).
  def score_aggregates
    privileged_categories = ReactionCategory.privileged.map(&:to_s)
    sql = ForemNative.article_score_aggregates_sql(id, user_id, organization_id, privileged_categories) ||
      legacy_score_aggregates_sql(privileged_categories)
    row = self.class.connection.select_rows(sql, "Article Score Aggregates").first

    comment_score_sum = if Integer(row[9]).zero? && !association(:comments).loaded?
                          Integer(row[8])
                        else
                          # Loaded comments pluck from memory, and a NULL score makes the Ruby sum
                          # raise; both keep the legacy behavior.
                          comments.pluck(:score).sum { |value| [value, -1].max }
                        end

    {
      reaction_points: Float(row[0]),
      privileged_reaction_points: Float(row[1]),
      user_reaction_points: Float(row[2]),
      featured_count: Integer(row[3]),
      negative_count: Integer(row[4]),
      context_note_count: score_context_note_count(Integer(row[5])),
      badge_bonus_weight_sum: Integer(row[6]),
      organization_baseline_score: score_organization_baseline(row[7]),
      comment_score_sum: comment_score_sum
    }
  end
  private :score_aggregates

  # In-memory (loaded or unsaved) associations win over the database values, as
  # `context_notes.size` and `organization&.baseline_score` did.
  def score_context_note_count(database_count)
    association = association(:context_notes)
    association.loaded? || association.target.any? ? context_notes.size : database_count
  end
  private :score_context_note_count

  def score_organization_baseline(database_value)
    return organization&.baseline_score || 0 if association(:organization).loaded?

    database_value.nil? ? 0 : Integer(database_value)
  end
  private :score_organization_baseline

  # The flat inputs of the score formula, in the order `ForemNative.article_update_score`
  # and `#legacy_update_score_values` expect them.
  def update_score_inputs(aggregates)
    index_minimum_score = Settings::UserExperience.index_minimum_score
    base_subscriber_adjustment = user.base_subscriber? ? index_minimum_score : 0
    spam_adjustment = user.spam? ? -500 : 0
    automod_label_adjustment = AUTOMOD_SCORE_ADJUSTMENTS[automod_label.to_sym] || 0
    established_user = user.score.to_i > 100 && !clear_and_obvious_spam? && !likely_spam?
    established_user_adjustment = established_user ? index_minimum_score.to_i : 0

    [
      aggregates[:reaction_points], spam_adjustment, aggregates[:user_reaction_points], base_subscriber_adjustment,
      aggregates[:featured_count], aggregates[:negative_count], aggregates[:context_note_count],
      automod_label_adjustment, aggregates[:badge_bonus_weight_sum], aggregates[:organization_baseline_score],
      established_user_adjustment, favorited?, max_score, user&.max_score.to_i, baseline_score,
      aggregates[:comment_score_sum]
    ]
  end
  private :update_score_inputs

  # Reference implementation of the score formula; used when an input falls outside
  # the native fast-path domain (and as the differential oracle in specs).
  def legacy_update_score_values(inputs)
    reaction_points, spam_adjustment, negative_reaction_adjustment, base_subscriber_adjustment,
      featured_count, negative_count, context_note_adjustment, automod_label_adjustment,
      badge_bonus_weight_sum, organization_baseline_score, established_user_adjustment,
      favorited, article_max_score, user_max_score, article_baseline_score, calculated_comment_score = inputs

    user_featured_count_adjustment = ([featured_count, 10].min + Math.log(featured_count + 1)).to_i
    user_negative_count_adjustment = 0
    if negative_count.positive?
      user_negative_count_adjustment = -([negative_count, 3].min + Math.log(negative_count + 1)).to_i
    end
    badge_reputation_bonus = Math.sqrt(badge_bonus_weight_sum).to_i

    self.score = reaction_points + spam_adjustment + negative_reaction_adjustment + base_subscriber_adjustment +
      user_featured_count_adjustment + user_negative_count_adjustment + context_note_adjustment +
      automod_label_adjustment + badge_reputation_bonus + organization_baseline_score + established_user_adjustment
    self.score = (score * 1.1).to_i + 10 if favorited
    accepted_max = [article_max_score, user_max_score].min
    accepted_max = [article_max_score, user_max_score].max if accepted_max.zero?
    self.score = article_baseline_score if article_baseline_score.positive? && score < article_baseline_score
    self.score = accepted_max if accepted_max.positive? && score > accepted_max

    # Each comment contributes at least -1 (applied per comment in `calculated_comment_score`).
    comment_score = if accepted_max.positive? && accepted_max < calculated_comment_score
                      accepted_max
                    else
                      calculated_comment_score
                    end
    [score, comment_score]
  end
  private :legacy_update_score_values

  def legacy_score_aggregates_sql(privileged)
    privileged_sql = if privileged.empty?
                       "0.0::float8"
                     else
                       Reaction.where(reactable_id: id, reactable_type: "Article", category: privileged)
                         .select("COALESCE(SUM(reactions.points), 0)").to_sql.then { |q| "(#{q})" }
                     end
    organization_sql = if organization_id
                         Organization.where(id: organization_id).select(:baseline_score).to_sql.then { |q| "(#{q})" }
                       else
                         "NULL::integer"
                       end
    <<~SQL.squish
      SELECT
        (#{Reaction.where(reactable_id: id, reactable_type: 'Article').select('COALESCE(SUM(reactions.points), 0)').to_sql}),
        #{privileged_sql},
        (#{Reaction.where(reactable_id: user_id, reactable_type: 'User').select('COALESCE(SUM(reactions.points), 0)').to_sql}),
        (#{Article.where(user_id: user_id, featured: true).select('COUNT(*)').to_sql}),
        (#{Article.where(user_id: user_id).where('score < -10').select('COUNT(*)').to_sql}),
        (#{ContextNote.where(article_id: id).select('COUNT(*)').to_sql}),
        (#{Badge.joins(:badge_achievements).where(badge_achievements: { user_id: user_id }).select('COALESCE(SUM(badges.bonus_weight), 0)').to_sql}),
        #{organization_sql},
        comment_totals.comment_score_sum, comment_totals.null_comment_scores
      FROM (
        #{Comment.where(commentable_id: id, commentable_type: 'Article').select('COALESCE(SUM(GREATEST(comments.score, -1)), 0) AS comment_score_sum', 'COUNT(*) FILTER (WHERE comments.score IS NULL) AS null_comment_scores').to_sql}
      ) AS comment_totals
    SQL
  end
  private :legacy_score_aggregates_sql

  def eligible_for_semantic_embedding?
    respond_to?(:semantic_embedding) &&
      score >= Settings::UserExperience.home_feed_minimum_score &&
      semantic_embedding.blank?
  end
  private :eligible_for_semantic_embedding?

  def trigger_semantic_embedding_generation
    return unless Ai::Base::DEFAULT_KEY.present?
    return unless eligible_for_semantic_embedding?

    GenerateArticleEmbeddingWorker.perform_async(id)
  end

  def trigger_freeform_context_note_generation
    return unless Ai::Base::DEFAULT_KEY.present?
    return if score < 50 || comment_score < 25
    return if published_at.blank? || published_at < 1.week.ago
    return if context_notes.exists?
    
    Articles::GenerateFreeformContextNoteWorker.perform_async(id)
  end

  def trigger_summary_generation
    return unless Ai::Base::DEFAULT_KEY.present?
    return if score < 50 || comment_score < 25
    return if ai_summary.present?

    Articles::GenerateSummaryWorker.perform_async(id)
  end

  def trigger_linked_domain_score_updates
    domain_ids = webpage_references.select(:linked_domain_id).distinct.pluck(:linked_domain_id)
    return if domain_ids.empty?

    domain_ids.each do |domain_id|
      LinkedDomains::UpdateScoreWorker.perform_async(domain_id)
    end
  end

  # This is specifically for regenerating an existing summary when body or title
  # change. First-time generation is still done by trigger_summary_generation
  # when eligible after score computation.
  def regenerate_summary_if_content_changed
    return unless Ai::Base::DEFAULT_KEY.present?
    return unless published?
    return unless saved_change_to_body_markdown? || saved_change_to_title?
    return if score < 50 || comment_score < 25
    return if ai_summary.blank?

    Articles::GenerateSummaryWorker.perform_async(id)
  end

  def co_author_ids_list
    co_author_ids.join(", ")
  end

  def co_authors_data
    User.where(id: co_author_ids).select(:id, :name, :username).as_json
  end

  def co_author_ids_list=(list_of_co_author_ids)
    self.co_author_ids = list_of_co_author_ids.split(",").map(&:strip)
  end

  def hidden_billboard_locations=(value)
    if value.nil?
      super([])
    elsif value.is_a?(Array)
      cleaned = value.filter_map { |loc| loc.to_s.strip.presence }.uniq
      known, unknown = cleaned.partition { |loc| Billboard::POST_PLACEMENTS.include?(loc) }
      super((Billboard::POST_PLACEMENTS & known) + unknown)
    else
      super
    end
  end

  def billboard_location_hidden?(placement_area)
    return false unless has_attribute?(:hidden_billboard_locations)

    locations = hidden_billboard_locations
    locations.is_a?(Array) && locations.include?(placement_area.to_s)
  end

  def plain_html
    html = processed_html.to_s
    return html unless html.include?("highlight__panel")

    ForemNative.strip_highlight_panels(html) || legacy_plain_html(html)
  end

  def followers
    # This will return an array, but the items will NOT be ActiveRecord objects.
    # The followers may also occasionally be nil because orphaned follows can possibly exist in the database.
    followers = user.followers_scoped.where(subscription_status: "all_articles").map(&:follower)

    if organization_id
      org_followers = organization.followers_scoped.where(subscription_status: "all_articles")
      followers += org_followers.map(&:follower)
    end

    followers.uniq.compact
  end

  def body_url?
    body_url.present? # Returns true if body_url is not nil or an empty string
  end

  def privileged_reaction_counts
    @privileged_reaction_counts ||= reactions.privileged_category.group(:category).count
  end

  def ordered_tag_adjustments
    tag_adjustments.includes(:user).order(:created_at).reverse
  end

  def async_score_calc
    return if !published? || destroyed?

    Articles::ScoreCalcWorker.perform_async(id)
  end

  def evaluate_and_update_column_from_markdown
    content_renderer = processed_content
    return unless content_renderer

    result = content_renderer.process_article
    return if LiquidEmbedReference.semantically_equal_html?(result.processed_html, processed_html)

    update_column(:processed_html, result.processed_html)
  rescue ContentRenderer::ContentParsingError => e
    Rails.logger.warn("Article #{id} evaluate_and_update_column_from_markdown failed: #{e.class}: #{ErrorMessages::Clean.call(e.message)}")
  end

  def labels=(input)
    adjusted_input = input.is_a?(String) ? input.delete(" ").split(",") : input
    self[:cached_label_list] = (adjusted_input || [])
  end

  def generate_context_notes
    tags.each do |tag|
      next unless tag.respond_to?(:context_note_instructions)
      next if tag.context_note_instructions.blank?
      next if context_notes.where(tag_id: tag.id).exists?

      Articles::GenerateContextNoteWorker.perform_async(id, tag.id)
    end
  end

  def set_default_subforem_id
    # Set subforem_id to default subforem ID if not already set and a default subforem exists
    return if subforem_id.present?
    return unless RequestStore.store[:default_subforem_id].present?

    self.subforem_id = RequestStore.store[:default_subforem_id]
  end

  def generate_video_embed_url
    if video_source_url.blank?
      # The cover video was removed: drop the embed derived from it. Only Mux
      # derives the thumbnail from the source URL, so user-provided thumbnails
      # are kept.
      if video_source_url_was.present?
        self.video = nil
        clear_mux_video_thumbnail
      end
      self.video_source_url = nil
      return
    end

    if video_source_url.include?("youtube.com") || video_source_url.include?("youtu.be")
      begin
        self.video = YoutubeParser.new(video_source_url).call
        clear_mux_video_thumbnail
        p "Parsed YouTube video URL: #{video}" if Rails.env.development?
      rescue StandardError => e
        Rails.logger.error("Error parsing YouTube video URL: #{e.message}")
      end
    elsif video_source_url.include?("player.mux.com")
      begin
        parser = MuxParser.new(video_source_url)
        self.video = parser.call
        self.video_thumbnail_url = mux_thumbnail_url(parser.video_id) if parser.video_id
        p "Parsed Mux video URL: #{video}" if Rails.env.development?
      rescue StandardError => e
        Rails.logger.error("Error parsing Mux video URL: #{e.message}")
      end
    elsif video_source_url.include?("twitch.tv")
      begin
        parser = TwitchParser.new(video_source_url)
        self.video = parser.call
        clear_mux_video_thumbnail
        p "Parsed Twitch video URL: #{video}" if Rails.env.development?
      rescue StandardError => e
        Rails.logger.error("Error parsing Twitch video URL: #{e.message}")
      end
    end
  end

  def clear_mux_video_thumbnail
    self.video_thumbnail_url = nil if video_thumbnail_url&.include?("image.mux.com")
  end

  def extract_url_from_status_title
    return unless status? && title.present? && body_url.blank?

    # Skip this if we're using the new add_urls_from_title_to_body path
    return if should_add_urls_from_title?

    url_pattern = %r{https?://[^\s]+}
    url_match = title.match(url_pattern)
    return unless url_match

    extracted_url = url_match[0]
    # Remove trailing punctuation that might not be part of the URL
    extracted_url = extracted_url.sub(/[.,;:!?)]+$/, "")

    # Set the extracted URL as body_url so it gets processed by set_markdown_from_body_url
    self.body_url = extracted_url
  end

  def mux_thumbnail_url(video_id)
    return unless video_id.present?

    "https://image.mux.com/#{video_id}/thumbnail.webp"
  end

  def set_markdown_from_body_url
    return unless body_url.present?

    # Don't run this for persisted articles - body_markdown should be immutable for status posts once created
    return if persisted?

    # Don't overwrite if body_markdown already contains this URL's embed tag
    # This prevents duplicating embed tags that were added by add_urls_from_title_to_body
    embed_tag = "{% embed #{body_url} minimal %}"
    return if body_markdown.to_s.include?(embed_tag)

    self.body_markdown = embed_tag
  end

  def collection_cleanup
    # Should only check to cleanup if Article was removed from collection
    return unless saved_change_to_collection_id? && collection_id.nil?

    collection = Collection.find(collection_id_before_last_save)
    return if collection.articles.count.positive?

    # Collection is empty
    collection.destroy
  end

  def detect_language
    return unless title_changed? || body_markdown_changed?

    self.language = Languages::Detection.call("#{title}. #{body_text}")
  end

  def search_score
    comments_score = (comments_count * 3).to_i
    partial_score = (comments_score + (public_reactions_count.to_i * 300 * user.reputation_modifier * score.to_i))
    calculated_score = hotness_score.to_i + partial_score
    calculated_score.to_i
  end

  def tag_keywords_for_search
    tags.pluck(:keywords_for_search).join
  end

  def calculated_path
    if organization
      "/#{organization.slug}/#{slug}"
    else
      "/#{username}/#{slug}"
    end
  end

  def set_caches
    return unless user

    self.cached_user_name = user_name
    self.cached_user_username = user_username
    self.path = calculated_path.downcase
  end

  # Refreshes organization-derived metadata and caches without running editorial validations or
  # unrelated save callbacks (such as outbound video duration fetches on legacy records).
  def refresh_organization_cache!
    previous_path = path
    attrs = {
      cached_organization: organization ? Articles::CachedEntity.from_object(organization) : nil,
      updated_at: Time.current
    }
    attrs[:path] = calculated_path.downcase if organization || user

    update_columns(attrs)

    if previous_path != path
      refresh_co_author_invitation_notifications
      update_notifications if notifications.any?
    end

    bust_cache
    collection&.touch
  end

  def normalize_title
    return unless title

    self.title = title
      .gsub(TITLE_CHARACTERS_ALLOWED, " ")
      # For status posts, preserve line breaks; for other posts, coalesce whitespace
      .gsub(type_of == "status" ? /[ \t]+/ : /\s+/, " ")
      .strip
  end

  def processed_content
    return @processed_content if @processed_content && !body_markdown_changed?
    return unless user

    @processed_content = ContentRenderer.new(body_markdown, source: self, user: user)
  end

  def title_length_based_on_type_of
    max_length = case type_of
                 when "full_post"
                   128
                 when "status"
                   256
                 else
                   128 # Default length if type_of is nil or another value
                 end
    if title.blank?
      errors.add(:title, "can't be blank")
    elsif title.gsub(/\p{Space}+/u, '').length > max_length
      errors.add(:title, "is too long (maximum is #{max_length} characters for #{type_of})")
    end
  end

  def replace_blank_title_for_status
    # Get content within H2 tags via regex
    self.title = "[Boost]" if title.blank? && type_of == "status"
  end

  def marked_as_spam_cannot_be_published
    errors.add(:base, I18n.t("models.article.marked_as_spam"))
  end

  def restrict_attributes_with_status_types
    return unless type_of == "status"

    # If the article is already persisted and body_markdown is being changed,
    # show a different error about edit restrictions
    # Check if the value actually changed, not just if Rails marked it as changed
    if persisted? && body_markdown_changed? && body_markdown_was != body_markdown
      errors.add(:body_markdown,
                 "cannot be modified for status type posts. Consider unpublishing if you need to make changes.")
      return
    end

    # Return early if this is already saved and the body_markdown hasn't changed
    return if persisted?

    # For new status types, allow body_markdown only if it contains embed tags from URLs in title
    if body_url.blank? && body_markdown.present?
      # Allow body_markdown if it only contains embed tags that were added from URLs in title
      unless body_markdown_only_contains_embed_tags_from_title?
        errors.add(:body_markdown, "is not allowed for status types")
      end
    elsif body_url.blank? && (main_image.present? || collection_id.present?)
      errors.add(:body_markdown, "is not allowed for status types")
    end
  end

  def restrict_type_based_on_role
    return if %w[full_post status].include?(type_of)

    # Only allow fullscreen_embed for super admins and admins
    return unless type_of == "fullscreen_embed" && !user.any_admin?

    errors.add(:type_of, "fullscreen_embed is only allowed for super admins and admins")
  end

  def title_unique_for_user_past_five_minutes
    # Validates that the user did not create an article with the same title in the last five minutes
    return unless user_id && title
    return unless new_record?

    return unless Article.where(user_id: user_id, title: title).where("created_at > ?", 5.minutes.ago).exists?

    errors.add(:title, "has already been used in the last five minutes")
  end

  def evaluate_markdown
    content_renderer = processed_content
    return unless content_renderer

    result = content_renderer.process_article

    self.processed_html = result.processed_html
    self.reading_time = result.reading_time

    front_matter = result.front_matter

    if front_matter.respond_to?(:any?) && front_matter.any?
      evaluate_front_matter(front_matter)
    elsif tag_list.any?
      set_tag_list(tag_list)
    end

    self.description = processed_description if description.blank?
  rescue ContentRenderer::ContentParsingError => e
    errors.add(:base, ErrorMessages::Clean.call(e.message))
  end

  def set_tag_list(tags)
    self.tag_list = [] # overwrite any existing tag with those from the front matter
    tag_list.add(tags, parse: true)
    self.tag_list = Tag.find_preferred_aliases_for(tag_list)
  end

  def fetch_video_duration
    return if video_source_url&.include?("youtube.com") || video_source_url&.include?("player.mux.com")

    if video.present? && video_duration_in_seconds.zero?
      url = video_source_url.gsub(".m3u8", "1351620000001-200015_hls_v4.m3u8")
      duration = 0
      HTTParty.get(url).body.split("#EXTINF:").each do |chunk|
        duration += chunk.split(",")[0].to_f
      end
      self.video_duration_in_seconds = duration
      duration
    end
  rescue StandardError => e
    Rails.logger.error(e)
  end

  def update_notifications
    Notification.update_notifications(self, %w[Published CoAuthor])
  end

  def update_notification_subscriptions
    NotificationSubscription.update_notification_subscriptions(self)
  end

  def before_destroy_actions
    bust_cache(destroying: true)
    user&.touch(:last_article_at)
    article_ids = user ? user.article_ids.dup : []
    if organization
      organization.touch(:last_article_at)
      article_ids.concat organization.article_ids
    end
    # perform busting cache in chunks in case there're a lot of articles
    # NOTE: `perform_bulk` takes an array of arrays as argument. Since the worker
    # takes an array of ids as argument, this becomes triple-nested.
    job_params = (article_ids.uniq.sort - [id]).each_slice(10).to_a.map { |ids| [ids] }
    Articles::BustMultipleCachesWorker.perform_bulk(job_params)
  end

  def evaluate_front_matter(hash)
    self.title = hash["title"] if hash["title"].present?
    set_tag_list(hash["tags"]) if hash["tags"].present?
    self.published = hash["published"] if %w[true false].include?(hash["published"].to_s)

    self.published_at = hash["published_at"] if hash["published_at"]
    self.published_at ||= parse_date(hash["date"]) if published

    set_main_image(hash)
    set_ai_disclosure_from_front_matter(hash)
    self.canonical_url = hash["canonical_url"] if hash["canonical_url"].present?
    set_originally_published_at_from_front_matter(hash)

    update_description = hash["description"].present? || hash["title"].present?
    self.description = hash["description"] if update_description

    self.collection_id = nil if hash["title"].present?
    return unless hash["series"].present?

    collection = Collection.find_series(hash["series"], user, organization: organization)
    self.collection_id = collection.id
  end

  def set_ai_disclosure_from_front_matter(hash)
    return unless Settings::General.enable_ai_disclosure

    raw_val = hash["ai_disclosure_level"] || hash["ai_disclosure"]

    if raw_val.nil?
      if hash["ai_generated"] == true || hash["ai_generated"] == "true"
        self.ai_disclosure_level = :fully_autonomous
      elsif hash["ai_assisted"] == true || hash["ai_assisted"] == "true"
        self.ai_disclosure_level = :some_ai
      end
      return
    end

    level = self.class.normalize_ai_disclosure_level(raw_val)
    self.ai_disclosure_level = level if level
  end

  def set_main_image(hash)
    # At one point, we have set the main_image based on the front matter. Forever will that now dictate the behavior.
    if main_image_from_frontmatter?
      self.main_image = hash["cover_image"]
    elsif hash.key?("cover_image")
      # They've chosen the set cover image in the front matter, so we'll proceed with that assumption.
      self.main_image = hash["cover_image"]
      self.main_image_from_frontmatter = true
    end
  end

  def parse_date(date)
    # once published_at exist, it can not be adjusted
    published_at || date || Time.current
  end

  def set_originally_published_at_from_front_matter(hash)
    return if hash["date"].blank?
    return unless published_from_feed || canonical_url.present?

    original_date = cast_front_matter_datetime(hash["date"])
    return if original_date.blank?

    if published_at.present?
      return unless original_date < published_at
    elsif !published_from_feed || original_date.future?
      return
    end

    self.originally_published_at = original_date if originally_published_at.blank? || scheduled? || !published
  end

  def cast_front_matter_datetime(value)
    return unless value.is_a?(String) || value.is_a?(Date) || value.is_a?(Time)

    cast_value = self.class.type_for_attribute(:originally_published_at).cast(value)
    cast_value if cast_value.respond_to?(:to_time)
  end

  # When an article is saved, it ensures that the tags that were adjusted by moderators and admins
  # remain adjusted. We do not allow the author to add or remove tags that were previously added or
  # removed by moderators and admins.
  #
  # This method is called before validation, so that the tag_list can be validated.
  #
  # @return [String] an array of tag names.
  def validate_tag
    if id.present?
      distinct_tag_adjustments = TagAdjustment.where(article_id: id, status: "committed")
        .select('DISTINCT ON ("tag_id") *')
        .order(:tag_id, updated_at: :desc, id: :desc)

      remove_tag_adjustments_from_tag_list(distinct_tag_adjustments)
      add_tag_adjustments_to_tag_list(distinct_tag_adjustments)
    end

    # check there are not too many tags
    return errors.add(:tag_list, I18n.t("models.article.too_many_tags")) if tag_list.size > MAX_TAG_LIST_SIZE

    validate_tag_name(tag_list)
  end

  def remove_tag_adjustments_from_tag_list(distinct_adjustments)
    tags_to_remove = distinct_adjustments.select { |adj| adj.adjustment_type == "removal" }.pluck(:tag_name)
    tag_list.remove(tags_to_remove, parse: true) if tags_to_remove.present?
  end

  def add_tag_adjustments_to_tag_list(distinct_adjustments)
    tags_to_add = distinct_adjustments.select { |adj| adj.adjustment_type == "addition" }.pluck(:tag_name)
    return if tags_to_add.blank?

    tag_list.add(tags_to_add, parse: true)
    self.tag_list = Tag.find_preferred_aliases_for(tag_list)
  end

  def validate_video
    if published && video_state == "PROGRESSING"
      return errors.add(:published,
                        I18n.t("models.article.video_processing"))
    end

    return unless user
    return if user.created_at && user.created_at <= 2.weeks.ago

    return unless video.present?

    # Allow linked videos (YouTube, Mux, Twitch) even for new users
    return if video_source_url.present? && (
      video_source_url.include?("youtube.com") ||
      video_source_url.include?("youtu.be") ||
      video_source_url.include?("player.mux.com") ||
      video_source_url.include?("twitch.tv")
    )

    errors.add(:video, I18n.t("models.article.video_unpermitted"))
  end

  def validate_collection_permission
    return unless collection && collection.user_id != user_id

    # Allow org members to add articles to org collections
    if collection.organization_id.present?
      org = collection.organization
      # Check if user is a member/admin of the collection's organization
      # and if the article is being published under that organization
      return if user.org_member?(org) && organization_id == collection.organization_id
    end

    errors.add(:collection_id, I18n.t("models.article.series_unpermitted"))
  end

  def validating_event_assignment?
    has_event = event_id.present? || (association(:event).loaded? && event.present?)
    has_event && (new_record? || will_save_change_to_event_id?)
  end

  def validate_event_assignment
    if event.nil?
      errors.add(:event_id, I18n.t("models.article.event_not_found"))
      return
    end

    unless event.allow_articles?
      errors.add(:event_id, I18n.t("models.article.event_articles_disabled"))
      return
    end

    return if event.accepting_articles?(as_admin: acting_as_event_admin?)

    errors.add(:event_id, I18n.t("models.article.event_not_accepting_articles"))
  end

  def acting_as_event_admin?
    return true if admin_update

    user.present? && (
      user.administrative_access_to?(resource: Event) ||
      (event.present? && user.administrative_access_to?(resource: event))
    )
  end

  def purge_previous_event_cache
    previous_event_id = saved_change_to_event_id.first
    return if previous_event_id.blank?

    previous_event = Event.select(:id, :event_name_slug, :event_variation_slug).find_by(id: previous_event_id)
    return unless previous_event

    EdgeCache::PurgeByKeyWorker.perform_async(previous_event.record_key, [previous_event.path])
  end

  def validate_co_authors
    return if co_author_ids.exclude?(user_id)

    errors.add(:co_author_ids, I18n.t("models.article.same_author"))
  end

  def validate_co_authors_must_not_be_the_same
    return if co_author_ids.uniq.count == co_author_ids.count

    errors.add(:base, I18n.t("models.article.unique_coauthor"))
  end

  def validate_co_authors_exist
    return if User.where(id: co_author_ids).count == co_author_ids.count

    errors.add(:co_author_ids, I18n.t("models.article.invalid_coauthor"))
  end

  # Co-authors who accepted an invitation consented to the credit themselves, so they don't need
  # to be members of the organization (e.g. a co-authored personal post moved under an org).
  def validate_co_authors_belong_to_organization
    accepted_ids = new_record? ? [] : co_author_invitations.accepted.pluck(:user_id)
    org_credited_ids = co_author_ids - accepted_ids
    return if org_credited_ids.empty?

    org_member_count = OrganizationMembership.active
      .where(organization_id: organization_id, user_id: org_credited_ids).count
    return if org_member_count == org_credited_ids.count

    errors.add(:co_author_ids, I18n.t("models.article.invalid_coauthor"))
  end

  def future_or_current_published_at
    # allow published_at in the future or within 15 minutes in the past
    return if !published || published_at.blank? || published_at > 15.minutes.ago

    errors.add(:published_at, I18n.t("models.article.future_or_current_published_at"))
  end

  def correct_published_at?
    return true unless changes["published_at"]

    # for drafts (that were never published before) or scheduled articles
    # => allow future or current dates, or no published_at
    if !published_at_was || published_at_was > Time.current
      # for articles published_from_feed (exported from rss) we allow past published_at
      if (published_at && published_at < 15.minutes.ago) && !published_from_feed
        errors.add(:published_at, I18n.t("models.article.future_or_current_published_at"))
      end
    else
      # for articles that have been published already (published or unpublished drafts) => immutable published_at
      # allow changes within one minute in case of editing via frontmatter w/o specifying seconds
      has_nils = changes["published_at"].include?(nil) # changes from nil or to nil
      close_enough = !has_nils && (published_at_was - published_at).between?(-60, 60)
      errors.add(:published_at, I18n.t("models.article.immutable_published_at")) if has_nils || !close_enough
    end
  end

  def canonical_url_must_not_have_spaces
    return unless canonical_url.to_s.match?(/[[:space:]]/)

    errors.add(:canonical_url, I18n.t("models.article.must_not_have_spaces"))
  end

  def validate_hidden_billboard_locations
    unless hidden_billboard_locations.is_a?(Array)
      errors.add(:hidden_billboard_locations, I18n.t("models.article.invalid_hidden_billboard_locations"))
      return
    end

    invalid_locations = hidden_billboard_locations - Billboard::POST_PLACEMENTS
    return if invalid_locations.empty?

    errors.add(
      :hidden_billboard_locations,
      I18n.t("models.article.invalid_hidden_billboard_locations_list", locations: invalid_locations.join(", ")),
    )
  end

  # Validates per-article and hourly @-mention rate limits based on the author's trust tier.
  def user_mentions_in_markdown
    return if created_at.present? && created_at.before?(MAX_USER_MENTION_LIVE_AT)

    # The "mentioned-user" css is added by Html::Parser#user_link_if_exists
    mentions_count = mentioned_user_link_count
    if mentions_count > Settings::RateLimit.mention_creation
      errors.add(:base,
                 I18n.t("models.article.mention_too_many", count: Settings::RateLimit.mention_creation))
      return
    end

    return unless mentions_count.positive? && user.present?

    other_mentioned_usernames = RateLimitChecker.extract_other_mentioned_usernames(
      processed_html,
      author_username: user.username,
    )
    return if other_mentioned_usernames.empty?

    max_for_user = user.rate_limiter.max_mentions_per_post
    if other_mentioned_usernames.size > max_for_user
      errors.add(:base, I18n.t("models.article.mention_too_many", count: max_for_user))
      return
    end

    return unless published?
    return unless user.rate_limiter.mention_rate_limit_reached?(
      new_mentions_count: other_mentioned_usernames.size,
      exclude_notifiable: self,
    )

    errors.add(:base, I18n.t("models.article.mention_rate_limit_reached"))
  end

  NON_APOSTROPHE_NUMERIC_ENTITY_REGEX = /&#(?!39;)/
  private_constant :NON_APOSTROPHE_NUMERIC_ENTITY_REGEX

  def mentioned_user_link_count
    html = processed_html.to_s
    ForemNative.count_mentioned_user_links(html) || legacy_mentioned_user_link_count(html)
  end

  def legacy_mentioned_user_link_count(html)
    unless html.include?("mentioned-user") ||
        (html.include?("&#") && html.match?(NON_APOSTROPHE_NUMERIC_ENTITY_REGEX))
      return 0
    end

    Nokogiri::HTML(html).css(".mentioned-user").size
  end
  private :mentioned_user_link_count, :legacy_mentioned_user_link_count

  # Atomically reserves hourly mention capacity under a user lock before saving a published article.
  def reserve_hourly_mention_capacity
    @hourly_mention_reservation = nil
    return unless published?
    return if created_at.present? && created_at.before?(MAX_USER_MENTION_LIVE_AT)
    return unless processed_html.present? && user.present?

    other_mentioned_usernames = RateLimitChecker.extract_other_mentioned_usernames(
      processed_html,
      author_username: user.username,
    )
    return if other_mentioned_usernames.empty?

    reservation = user.rate_limiter.reserve_mentions!(
      new_mentions_count: other_mentioned_usernames.size,
      exclude_notifiable: self,
    )
    if reservation.nil?
      errors.add(:base, I18n.t("models.article.mention_rate_limit_reached"))
      throw(:abort)
    end

    @hourly_mention_reservation = reservation
  end

  # Records the article's persisted ID against the hourly mention cache after save.
  def commit_hourly_mention_reservation
    return unless @hourly_mention_reservation && user.present?

    user.rate_limiter.record_notifiable_mentions(self, @hourly_mention_reservation[:count])
    @hourly_mention_reservation = nil
  end

  # Releases any reserved hourly mention capacity if the save transaction rolls back.
  def release_hourly_mention_reservation
    return unless @hourly_mention_reservation && user.present?

    user.rate_limiter.release_mentions(@hourly_mention_reservation, notifiable: self)
    @hourly_mention_reservation = nil
  end

  def create_slug
    if slug.blank? && title.present? && !published
      self.slug = title_to_slug + "-temp-slug-#{rand(10_000_000)}"
    elsif should_generate_final_slug?
      self.slug = title_to_slug
    end
  end

  def should_generate_final_slug?
    (title && published && slug.blank?) ||
      (title && published && slug.include?("-temp-slug-"))
  end

  def create_password
    return if password.present?

    self.password = SecureRandom.hex(60)
  end

  def set_cached_entities
    self.cached_organization = organization ? Articles::CachedEntity.from_object(organization) : nil
    self.cached_user = user ? Articles::CachedEntity.from_object(user) : nil
  end

  def set_all_dates
    set_crossposted_at
    set_last_comment_at
    set_nth_published_at
  end

  def set_published_date
    self.published_at = Time.current if published && published_at.blank?
  end

  def set_crossposted_at
    return unless published_from_feed

    if published && scheduled?
      self.crossposted_at = published_at
    elsif !published && (scheduled? || published_at_was&.future?)
      self.crossposted_at = nil
    elsif published && refresh_crossposted_at_on_publish?
      self.crossposted_at = Time.current
    end
  end

  def refresh_crossposted_at_on_publish?
    crossposted_at.blank? ||
      crossposted_at.future? ||
      (published_at_changed? && published_at_was&.future?)
  end

  def set_last_comment_at
    return unless published_at.present? && last_comment_at == "Sun, 01 Jan 2017 05:00:00 UTC +00:00"

    self.last_comment_at = published_at
    user.touch(:last_article_at)
    organization&.touch(:last_article_at)
  end

  def set_nth_published_at
    if !published && (scheduled? || published_at_was&.future?)
      self.nth_published_by_author = 0
      return
    end
    return unless nth_published_by_author.to_i.zero? && published

    published_article_ids = user.articles.published.from_subforem.order(published_at: :asc).ids
    index = published_article_ids.index(id)

    self.nth_published_by_author = (index || published_article_ids.size) + 1
  end

  def title_to_slug
    truncated_title = title.size > 100 ? title[0..100].split[0...-1].join(" ").presence || title[0..100] : title
    "#{Sterile.sluggerize(truncated_title)}-#{rand(100_000).to_s(26)}"
  end

  def touch_actor_latest_article_updated_at(destroying: false)
    return unless destroying || saved_changes.keys.intersection(%w[title cached_tag_list published archived]).present?

    user&.touch(:latest_article_updated_at)
    organization&.touch(:latest_article_updated_at)
  end

  def bust_cache(destroying: false)
    if !destroying && saved_change_to_hidden_billboard_locations?
      ActiveRecord.after_all_transactions_commit do
        purge
        async_bust(destroying: destroying)
      end
    else
      purge
      async_bust(destroying: destroying)
    end
    touch_actor_latest_article_updated_at(destroying: destroying)
  end

  def generate_social_image
    # Posts with a cover or a video share that image instead (see Articles::SocialImage).
    return if main_image.present? || video_thumbnail_url.present? || !published

    change = social_image.blank? ||
      saved_change_to_attribute?(:title) ||
      saved_change_to_attribute?(:published_at) ||
      saved_change_to_attribute?(:user_id) || # the image shows the author's name, avatar, and brand color
      saved_change_to_attribute?(:reading_time) || # the image shows the reading time
      video_thumbnail_removed? || # stored card may be stale after video removal or provider switch
      social_image_quote_changed?
    return unless change

    # Enqueue after commit so the worker sees the saved article (and its published state).
    ActiveRecord.after_all_transactions_commit { Images::SocialImageWorker.perform_async(id, self.class.name) }
  end

  def video_thumbnail_removed?
    saved_change_to_attribute?(:video_thumbnail_url) && attribute_before_last_save(:video_thumbnail_url).present?
  end

  # The generated image quotes the opening of the post, so only body edits that
  # change that quote need a new image.
  def social_image_quote_changed?
    return false unless saved_change_to_attribute?(:processed_html)

    Images::SocialImageQuote.from_html(attribute_before_last_save(:processed_html), title) !=
      Images::SocialImageQuote.call(self)
  end

  def calculate_base_scores
    self.hotness_score = 1000 if hotness_score.blank?
  end

  def create_conditional_autovomits
    return if skip_autovomits
    return unless published
    content_or_initial_publish_changed =
      saved_change_to_body_markdown? ||
      saved_change_to_title? ||
      saved_change_to_published? ||
      (published_at.present? && published_at > 1.minute.ago && !scheduled? && no_moderation_label?)
    return unless content_or_initial_publish_changed

    # Enqueue after commit so the worker sees the saved article (and its published state).
    ActiveRecord.after_all_transactions_commit { Articles::HandleSpamWorker.perform_async(id) }
  end

  def async_bust(destroying: false)
    if destroying
      enqueue_deleted_article_cache_bust
    else
      Articles::BustCacheWorker.perform_async(id)
    end
  end

  def enqueue_deleted_article_cache_bust
    delay = BustCacheBaseWorker::AFTER_COMMIT_DELAY
    Articles::BustDeletedArticleCacheWorker.perform_in(
      delay,
      Articles::BustDeletedArticleCacheWorker.attributes_for(self),
    )
    return unless published && (in_home_page_hot_articles? || decorate.discussion?)

    EdgeCache::PurgeByKeyWorker.perform_in(delay, *Users::DeleteArticles::HOME_PAGE_PURGE_ARGS)
  end

  def in_home_page_hot_articles?
    self.class.published.order(hotness_score: :desc)
      .limit(Users::DeleteArticles::HOME_PAGE_ARTICLES_COUNT)
      .ids
      .include?(id)
  end

  def touch_collection
    collection.touch if collection && previous_changes.present?
  end

  def schedule_cache_bust
    return unless published? && scheduled?
    return unless saved_change_to_published_at?

    Articles::BustCacheWorker.perform_at(published_at, id)
  end

  def enrich_image_attributes
    return unless saved_change_to_attribute?(:processed_html) || saved_change_to_attribute?(:main_image)

    ::Articles::EnrichImageAttributesWorker.perform_async(id)
  end

  def sync_organization_references
    return unless published? || (saved_change_to_published? && !previously_new_record?)
    return unless saved_change_to_body_markdown? || saved_change_to_published? ||
      saved_change_to_organization_id?

    ::Articles::SyncOrganizationReferencesWorker.perform_async(id)
  end

  def detect_code_block_languages
    return unless Ai::FunctionConfig.available?(:code_block_language_detection)
    return unless saved_change_to_body_markdown?
    return unless ::Articles::DetectCodeBlockLanguages.contains_unlabeled_code_blocks?(body_markdown)

    ::Articles::DetectCodeBlockLanguagesWorker.perform_async(id)
  end

  def remove_prohibited_unicode_characters
    return unless title&.match?(BIDI_CONTROL_CHARACTERS)

    bidi_stripped = title.gsub(BIDI_CONTROL_CHARACTERS, "")
    self.title = bidi_stripped if bidi_stripped.blank? # title only contains BIDI characters = blank title
  end

  # Sometimes published_at is set to a date *way way too far in the future*, likely a parsing mistake. Let's nullify.
  # Do this instead of invlidating the record, because we want to allow the user to fix the date and publish as needed.
  def remove_invalid_published_at
    return if published_at.blank?

    self.published_at = nil if published_at > 5.years.from_now
  end

  # When an article's organization changes (or is cleared), any Organization-type
  # ProfilePin pointing at it is pinning a post the org no longer has. Remove it so
  # it stops counting toward that org's 5-pin cap and doesn't linger on its page.
  def remove_stale_organization_pin
    old_organization_id = organization_id_before_last_save
    return if old_organization_id.blank?

    ProfilePin.where(profile_type: "Organization", profile_id: old_organization_id,
                      pinnable_type: "Article", pinnable_id: id).delete_all
  end

  def remove_stale_organization_notices
    old_organization_id = organization_id_before_last_save
    return if old_organization_id.blank?

    article_notices.organization_owned.where.not(owner_id: organization_id).find_each(&:destroy!)
  end

  def recompile_organization_pages
    # Skip recompiling on updates if only updated_at or semantic_embedding changed
    if !destroyed? && previous_changes.any? && (previous_changes.keys - %w[updated_at semantic_embedding]).empty?
      return
    end

    was_published = destroyed? ? published? : published_before_last_save
    is_published = published?
    return unless is_published || was_published

    org_ids_to_recompile = []
    if destroyed?
      org_ids_to_recompile << organization_id
    elsif saved_change_to_organization_id?
      org_ids_to_recompile << organization_id_before_last_save
      org_ids_to_recompile << organization_id
    else
      org_ids_to_recompile << organization_id
    end

    org_ids_to_recompile.compact.uniq.each do |org_id|
      next unless FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[org_id])

      Organizations::RecompilePagesWorker.perform_async(org_id)
    end
  end

  # === ActivityTrackable (Customer.io CDP activity events) ===
  # article_published / _boosted / _updated / _unpublished / _deleted.
  # Drafts stay silent until they go live.

  # body_markdown is deliberately absent; it can run to hundreds of KB.
  def trackable_activity_payload
    {
      "title" => title,
      "description" => description,
      "path" => path,
      "type_of" => type_of,
      "published_at" => published_at&.iso8601,
      "tag_list" => cached_tag_list.to_s.split(",").map(&:strip).reject(&:blank?),
      "organization_id" => organization_id,
      "subforem_id" => subforem_id
    }
  end

  # A draft was never announced, so neither its edits nor its deletion emit.
  def trackable_activity_event(phase)
    case phase
    when :created then publication_event if published?
    when :updated then trackable_update_event
    when :destroyed then "article_deleted" if published?
    end
  end

  def trackable_update_event
    changed_keys = trackable_changed_keys
    return (published? ? publication_event : "article_unpublished") if changed_keys.include?("published")
    return unless published?

    "article_updated" if changed_keys.intersect?(TRACKABLE_UPDATE_KEYS)
  end

  # The quickie composer (articleReactions.js) posts a status embedding the
  # boosted article, which emits article_boosted instead of article_published.
  def publication_event
    boosted_id = boosted_article_id
    return "article_published" unless boosted_id

    ["article_boosted", {
      "boosted_article_id" => boosted_id,
      "boosted_article_user_id" => Article.where(id: boosted_id).pick(:user_id)
    }]
  end

  # body_url is an attr_accessor set during the create request, so this only
  # resolves on create; a status published later falls back to _published.
  def boosted_article_id
    return unless status? && body_url.present?

    type, id = LiquidEmbedExtractor.derive_reference("embed", body_url)
    id if type == "Article"
  end

  # Going live also reports each challenge the post enters, as its own event so
  # Customer.io can trigger on it without parsing tag_list. Challenge tags added
  # to an already-published post don't emit.
  def emit_activity_event(phase, **)
    super
    return unless published?
    return unless phase == :created || (phase == :updated && trackable_changed_keys.include?("published"))

    tag_names = cached_tag_list.to_s.split(",").map(&:strip).compact_blank
    Event.challenges_entered_by(tag_names, at: published_at || Time.current).each do |challenge|
      enqueue_trackable_event("challenge_submitted", properties_override: challenge.challenge_trackable_properties)
    end
  end
  private :trackable_activity_payload, :trackable_activity_event, :trackable_update_event,
          :publication_event, :boosted_article_id, :emit_activity_event

  private

  def admin_published_user?
    return false unless user

    user.any_admin? ||
      user.id == Settings::General.mascot_user_id ||
      user.id == Settings::Community.staff_user_id
  end

  def bust_cached_admin_welcome_thread
    return unless published?
    return unless cached_tag_list.to_s.match?(/(?:^|,)\s*welcome(?:\s*,|$)/)
    return unless admin_published_user?

    if subforem_id.present?
      self.class.bust_cached_admin_published_with("welcome", subforem_id: subforem_id)
    end
    self.class.bust_cached_admin_published_with("welcome")
  end

  def should_add_urls_from_title?
    # Only add URLs from title for quickie posts (status type) that have a title with URLs
    # Only run this when the title has changed or it's a new record to avoid duplicating embed tags
    type_of == "status" && title.present? && extract_urls_from_title.any? && (new_record? || title_changed?)
  end

  def add_urls_from_title_to_body
    urls = extract_urls_from_title
    return if urls.empty?

    # Create embed tags for each URL found in the title
    embed_tags = urls.map { |url| "{% embed #{url} minimal %}" }.join("\n")

    # Add the embed tags to the body_markdown
    self.body_markdown = if body_markdown.present?
                           "#{body_markdown}\n\n#{embed_tags}"
                         else
                           embed_tags
                         end
  end

  def extract_urls_from_title
    return [] unless title.present?

    # Regex to match URLs in the title
    # This regex matches http/https URLs, including those with query parameters and fragments
    url_regex = %r{https?://[^\s<>"{}|\\^`\[\]]+}

    urls = title.scan(url_regex).uniq
    # Remove trailing punctuation that might not be part of the URL
    urls.map { |url| url.sub(/[.,;:!?)]+$/, "") }
  end

  def enqueue_generate_embedding
    return unless Ai::Base::DEFAULT_KEY.present?

    content_changed = saved_change_to_title? || saved_change_to_body_markdown?
    return unless content_changed
    return unless respond_to?(:semantic_embedding)
    return unless score >= Settings::UserExperience.home_feed_minimum_score

    GenerateArticleEmbeddingWorker.perform_async(id)
  end

  def body_markdown_only_contains_embed_tags_from_title?
    return false unless body_markdown.present?
    return false unless title.present?

    # Get URLs from title
    urls_from_title = extract_urls_from_title
    return false if urls_from_title.empty?

    # Create the expected embed tags
    expected_embed_tags = urls_from_title.map { |url| "{% embed #{url} minimal %}" }

    # Clean the body_markdown (remove extra whitespace and newlines)
    cleaned_body = body_markdown.strip.squeeze("\n")

    # Check if the body_markdown contains only the expected embed tags
    # Allow for some whitespace variations
    expected_content = expected_embed_tags.join("\n")

    # Normalize both strings for comparison
    normalized_body = cleaned_body.gsub(/\s+/, " ").strip
    normalized_expected = expected_content.gsub(/\s+/, " ").strip

    normalized_body == normalized_expected
  end

  def update_dependent_embeds_if_needed
    if destroyed? || previously_new_record?
      return unless published?

      Articles::UpdateDependentEmbedsWorker.schedule_for_article_change(
        id,
        organization_ids: [organization_id].compact,
        tag_names: [cached_tag_list].compact_blank,
        membership_changed: true,
      )
      return
    end

    return unless article_embed_key_info_changed?
    return unless published? || published_before_last_save

    org_ids, tag_lists, membership_changed = build_article_embed_change_context
    Articles::UpdateDependentEmbedsWorker.schedule_for_article_change(
      id,
      organization_ids: org_ids,
      tag_names: tag_lists,
      membership_changed: membership_changed,
    )
  end

  def article_embed_key_info_changed?
    saved_changes.keys.intersect?(EMBED_CARD_CHANGE_ATTRIBUTES)
  end

  def build_article_embed_change_context
    org_ids = [organization_id_before_last_save, organization_id].compact.uniq
    tag_lists = [cached_tag_list_before_last_save, cached_tag_list].compact_blank.uniq
    membership_changed = saved_changes.keys.intersect?(EMBED_MEMBERSHIP_CHANGE_ATTRIBUTES)
    [org_ids, tag_lists, membership_changed]
  end

  def notify_co_author_changes
    before, after = saved_change_to_co_author_ids
    removed_user_ids = Array.wrap(before).map(&:to_i) - Array.wrap(after).map(&:to_i)

    Notification.send_to_co_authors(self, removed_user_ids)
  end

  # Keeps accepted invitations in step with co_author_ids when the credit list is edited directly
  # (org co-author picker, admin tools), so an accepted invitation always means a credited co-author.
  def remove_uncredited_co_author_invitations
    co_author_invitations.accepted.where.not(user_id: co_author_ids).destroy_all
  end

  # Invitations are only for personal posts, so any still pending lapse when the post moves under
  # an organization. Co-authors who already accepted stay credited.
  def withdraw_pending_co_author_invitations
    co_author_invitations.pending.destroy_all
  end

  def refresh_co_author_invitation_notifications
    article_data = { "id" => id, "title" => title, "path" => current_state_path }
    Notification.where(notifiable_type: "CoAuthorInvitation", notifiable_id: co_author_invitations.select(:id))
      .find_each do |notification|
        notification.update!(json_data: notification.json_data.merge("article" => article_data))
      end
  end

  # Uses `AS_HTML` without libxml2's `FORMAT` flag so fallback HTML stays consistent with
  # `processed_html` (and `ForemNative.strip_highlight_panels`) instead of injecting
  # pretty-printed newlines into lists, figures, and divs only when a code block is present.
  def legacy_plain_html(html)
    doc = Nokogiri::HTML.fragment(html)
    doc.search(".highlight__panel").each(&:remove)
    doc.to_html(save_with: Nokogiri::XML::Node::SaveOptions::AS_HTML)
  end

  def cleanup_memberships_if_unpublished
    concept_memberships.destroy_all
    trend_memberships.destroy_all
  end
end
