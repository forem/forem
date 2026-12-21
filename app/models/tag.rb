# We allow content creators to "tag" their content.  This model helps
# define what we mean when we "tag" something.
#
# These tags can be arbitrary or supported (e.g. `tag.supported ==
# true`). Some tags have moderators.  These tags can create a
# defacto "sub-community" within a Forem.
#
# Sometimes we need to consolidate tags (e.g. rubyonrails and rails).
# In this case, we mark one of those tags as an alias for the other
# (via `alias_for`).  The direct tags is the "preferred" tag
# (e.g. not the alias).
#
# @note models with `acts_as_taggable_on` declarations (e.g., Article and Listing)
# @see https://developers.forem.com/technical-overview/architecture/#tags for more discussion
class Tag < ActsAsTaggableOn::Tag
  attr_accessor :tag_moderator_id, :remove_moderator_id

  acts_as_followable
  resourcify

  # This model doesn't inherit from ApplicationRecord so this has to be included
  include Purgeable
  include PgSearch::Model
  include AlgoliaSearchable

  # @note Even though we have a data migration script (see further
  #       comments below), as of <2022-01-04 Tue> we had 5 tags where
  #       the `alias_for == ""` (ideally they should be nil).  This
  #       change will help us achieve that goal.
  #
  # @see https://github.com/forem/forem/blob/72bb284ba73c3df8aa11525427b1dfa1ceba39df/lib/data_update_scripts/20211115154021_nullify_invalid_tag_fields.rb
  include StringAttributeCleaner.nullify_blanks_for(:alias_for)
  ALLOWED_CATEGORIES = %w[uncategorized language library tool site_mechanic location subcommunity].freeze
  HEX_COLOR_REGEXP = /\A#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{3})\z/
  SUPPORTED_TAGS_SURROGATE_KEY = "supported_tags".freeze
  ATTRIBUTES_FOR_SERIALIZATION = %i[id name bg_color_hex text_color_hex short_summary badge_id].freeze
  # tags.hotness_score is a 4-byte integer column
  HOTNESS_SCORE_RANGE = (-(2**31)..((2**31) - 1))

  belongs_to :badge, optional: true

  has_many :articles, through: :taggings, source: :taggable, source_type: "Article"
  has_many :billboards, class_name: "Billboard", through: :taggings, source: :taggable, source_type: "Billboard"
  has_many :subforem_relationships, class_name: "TagSubforemRelationship", dependent: :destroy
  has_many :trends, dependent: :nullify

  mount_uploader :profile_image, ProfileImageUploader
  mount_uploader :social_image, ProfileImageUploader

  validates :text_color_hex, format: HEX_COLOR_REGEXP, allow_nil: true
  validates :bg_color_hex, format: HEX_COLOR_REGEXP, allow_nil: true
  validates :category, presence: true, inclusion: { in: ALLOWED_CATEGORIES }

  validate :validate_alias_for, if: :alias_for?
  validate :validate_name, if: :name?

  before_validation :evaluate_markdown
  before_validation :tidy_short_summary
  before_validation :pound_it

  before_save :calculate_hotness_score
  before_save :mark_as_updated

  after_destroy :clear_flare_tag_cache, if: :flare_tag?
  after_save :update_suggested_tags, if: :saved_change_to_suggested?
  after_save :clear_flare_tag_cache, if: :flare_tag_cache_invalidated?
  after_commit :bust_cache
  after_commit :purge_tag_lists, on: :create
  after_commit :resolve_pending_liquid_embed_references, on: :create

  # @note Even though we have a data migration script (see further
  #       comments below), as of <2022-01-04 Tue> we had 5 tags where
  #       the alias_for was "" (ideally they should be nil).  Once we
  #       have the StringAttributeCleaner (see above) in place, and
  #       our next data migration runs, we can remove the [nil, ""]
  #       and favor `where(alias_for: nil)`.
  #
  # @see https://github.com/forem/forem/blob/72bb284ba73c3df8aa11525427b1dfa1ceba39df/lib/data_update_scripts/20211115154021_nullify_invalid_tag_fields.rb
  scope :aliased, -> { where.not(alias_for: [nil, ""]) }

  # @note We had named the concept of a tag that was an alias;
  #       however, prior to adding this scope, we didn't have a name
  #       for a non-aliased tag (aside from "not an alias").  With
  #       this scope we have a name.
  scope :direct, -> { where(alias_for: [nil, ""]) }

  scope :select_attributes_for_serialization, -> { select(ATTRIBUTES_FOR_SERIALIZATION) }

  pg_search_scope :search_by_name,
                  against: :name,
                  using: { tsearch: { prefix: true } }

  scope :eager_load_serialized_data, -> {}
  scope :supported, -> { where(supported: true) }
  scope :from_subforem, lambda { |subforem_id = nil|
    return where(supported: true) if Subforem.disabled_by_env?

    subforem_id ||= RequestStore.store[:subforem_id]
    # Include subforem_relationships and return tags that are in that relationship
    if subforem_id.present? && subforem_id == RequestStore.store[:root_subforem_id]
      # No additional conditions; just return the current scope
      where(supported: true)
    elsif subforem_id.present?
      joins(:subforem_relationships)
        .where(subforem_relationships: { subforem_id: subforem_id })
    else
      # No subforem_id provided, so return all tags
      where(supported: true)
    end
  }

  scope :suggested_for_onboarding, -> { where(suggested: true) }

  # Purges the edge-cached list of supported tags (e.g. /api/tags/supported).
  def self.purge_supported_tags
    EdgeCache::PurgeByKey.call(SUPPORTED_TAGS_SURROGATE_KEY)
  end

  def self.valid_categories
    ALLOWED_CATEGORIES
  end

  def self.aliased_name(word)
    tag = find_by(name: word.downcase)
    return unless tag

    tag.alias_for.presence || tag.name
  end

  def self.find_preferred_alias_for(word)
    find_by(name: word.downcase)&.alias_for.presence || word.downcase
  end

  def self.find_preferred_aliases_for(words)
    return [] if words.blank?

    downcased = words.map(&:downcase)
    aliases = where(name: downcased).where.not(alias_for: [nil, ""]).pluck(:name, :alias_for).to_h
    downcased.map { |word| aliases[word] || word }
  end

  # While this non-end user facing flag is "in play", our goal is to say that when it's "false"
  # we'll preserve existing behavior.  And when true, we're testing out new behavior.  This way we
  # can push up changes and refactor towards improvements without unleashing a large pull request
  # with many tendrils.
  #
  # @return [TrueClass] when we want to favor the "accessible_name" for the tag.
  # @return [FalseClass] when we will use the all lower case name for the tag.
  #
  # @note This is a feature flag we're using to ease refactoring towards accessible tag labels.
  #       Eventually, we would remove this method and always favor accessible names.
  #
  # @todo When we've fully tested this feature, we'll allways return true, and can effectively
  #       remove it.
  def self.favor_accessible_name_for_tag_label?
    FeatureFlag.enabled?(:favor_accessible_name_for_tag_label)
  end

  # @param follower [#id, #class_name] An object who's class "acts_as_follower" (e.g. a User).
  #
  # @return [ActiveRecord::Relation<Tag>] with the "points" attribute and limited field selection
  #         for presenting followed tags on the front-end.
  #
  # @note This method will also add the follower's "points" for the given tag.  In the
  #       ActiveRecord::Base implementation, we can add "virtual" attributes by including them in
  #       the select statement (as shown in the method implementation).  Doing this can sometimes
  #       result in a surprise, so you may want to consider casting the results into a well-defined
  #       data structure.  But then you might be looking at implementing the DataMapper pattern.
  #
  #
  # @example
  #   Below is the SQL generated:
  #
  #   ```sql
  #     SELECT tags.*, "followings"."points"
  #       FROM "tags"
  #         INNER JOIN "follows" "followings"
  #           ON "followings"."followable_type" = 'ActsAsTaggableOn::Tag'
  #           AND "followings"."followable_id" = "tags"."id"
  #       WHERE "followings"."follower_id" = 1
  #          AND "followings"."follower_type" = 'User'
  #     ORDER BY "tags"."hotness_score" DESC
  #   ```
  #
  # @see Tag#points
  #
  # @see UserDecorator::CACHED_TAGGED_BY_USER_ATTRIBUTES for discussion on why we're selecting this.
  #
  # @todo should we sort by hotness score?  Wouldn't the user's points make more sense?
  def self.followed_tags_for(follower:)
    Tag
      .select(
        "tags.bg_color_hex",
        "tags.hotness_score",
        "tags.id",
        "tags.name",
        "tags.text_color_hex",
        "followings.points",
      )
      .joins(:followings)
      .where("followings.follower_id" => follower.id, "followings.follower_type" => follower.class_name)
      .order(hotness_score: :desc)
  end

  # Same tags as `Tag.with_role(:tag_moderator, user)`, but avoids rolify's
  # `roles.resource_id IS NULL OR roles.resource_id = tags.id` join condition,
  # which forces a sequential scan of the whole tags table.  We only fall back
  # to rolify when the user holds a class-wide (resource_id IS NULL) role, since
  # that grants every tag.
  #
  # @param user [User]
  # @return [ActiveRecord::Relation<Tag>]
  def self.moderated_by(user)
    roles = user.roles.where(name: "tag_moderator", resource_type: "Tag")
    return with_role(:tag_moderator, user) if roles.exists?(resource_id: nil)

    where(id: roles.select(:resource_id))
  end

  # returns the tags that are followed by the user
  # @param user [User] the user to check
  # @param points [Range] the range of explicit points to check for (default is 0 (including 0) to infinity)
  # @return [ActiveRecord::Relation<Tag>] the tags followed by the user
  def self.followed_by(user, explicit_points = (0...))
    joins("INNER JOIN follows ON tags.id = follows.followable_id")
      .where(follows: { follower_id: user.id, followable_type: "ActsAsTaggableOn::Tag",
                        explicit_points: explicit_points })
      .order("follows.points DESC")
  end

  # returns the tags that are anti-followed (hidden) by the user. It uses the followed_by method
  # and passes in a range of -infinity to 0 (excluding 0).
  # @param user [User] the user to check
  # @return [ActiveRecord::Relation<Tag>] the tags anti-followed by the user (for hidden tags)
  def self.antifollowed_by(user)
    followed_by(user, (...0))
  end

  # @return [String]
  #
  # @see ApplicationRecord#class_name
  def class_name
    self.class.name
  end

  def submission_template_customized(param_0 = nil)
    submission_template&.gsub("PARAM_0", param_0)
  end

  def tag_moderators
    role_ids = Role.where(name: "tag_moderator", resource_type: "Tag", resource_id: [nil, id])
      .or(Role.where(name: "tag_moderator", resource_type: nil, resource_id: nil))
      .ids
    return User.none if role_ids.empty?

    User.where(id: UserRole.where(role_id: role_ids).select(:user_id))
  end

  def tag_moderator_ids
    tag_moderators.order(id: :asc).ids
  end

  def validate_name
    errors.add(:name, I18n.t("errors.messages.too_long", count: 30)) if name.length > 30
    # [:alnum:] is not used here because it supports diacritical characters.
    # If we decide to allow diacritics in the future, we should replace the
    # following regex with [:alnum:].
    errors.add(:name, I18n.t("errors.messages.contains_prohibited_characters")) unless name.match?(/\A[[:alnum:]]+\z/i)
  end

  # @note In the future we envision always favoring pretty name over the given name.
  #
  # @todo When we "rollout this feature" remove the guard clause and adjust the corresponding spec.
  def accessible_name
    return name unless self.class.favor_accessible_name_for_tag_label?

    pretty_name.presence || name
  end

  def errors_as_sentence
    errors.full_messages.to_sentence
  end

  # What's going on here?  There are times where we want our "Tag" object to have a "points"
  # attribute; for example when we want to render the tags a user is following and the points we've
  # calculated for that following.  (Yes that is a short-circuit and we could perhaps make a more
  # appropriate data structure, but that's our current state as of <2022-01-21 Fri>.)
  #
  # @see Tag.followed_tags_for for details on injecting the "points" attribute on the Tag
  #      object's attributes.
  #
  # @note The @points can be removed when we remove `attr_writer :points`
  #
  # @see Follows::UpdatePointsWorker for details on how :points are calculated from the :explicit_points
  # @see Tag#explicit_points
  # @see Tag#implicit_points
  def points
    attributes["points"] || @points || 0
  end

  # @!attribute [rw] explicit_points
  #
  #   These values are set by the user.  The `Follows::UpdatePointsWorker` runs calculations on the
  #   points to determine the explicit points.
  #
  #   @see ./app/views/dashboards/following_tags.html.erb

  # @!attribute [rw] implicit_points
  #
  #   This value is calculated.  The `Follows::UpdatePointsWorker` runs calculations on the points
  #   to determine the explicit points.
  #
  #   @see ./app/views/dashboards/following_tags.html.erb

  # @deprecated [@jeremyf] in moving towards adding the :points attribute via ActiveRecord query
  #             instantiation, this is not needed.  But it's here for later removal
  attr_writer :points
  attr_writer :subforem_ids

  private

  def tidy_short_summary
    self.short_summary = ActionController::Base.helpers.strip_tags(short_summary)
  end

  def evaluate_markdown
    self.rules_html = MarkdownProcessor::Parser.new(rules_markdown).evaluate_markdown
    self.wiki_body_html = MarkdownProcessor::Parser.new(wiki_body_markdown).evaluate_markdown
  end

  # @note The following implementation echoes the past hotness score,
  #       but favors expected values instead of random numbers for
  #       each article (see SHA
  #       98e97e7aa8e0fc163cd7d9b063f51f01ab10a189).
  def calculate_hotness_score
    # SELECT
    #     (SUM(comments_count) * 14 + SUM(score)) AS partial_score,
    #     COUNT(id) AS article_count
    #   FROM articles
    #   WHERE
    #     (cached_tag_list ~ '[[:<:]]javascript[[:>:]]')
    #     AND (articles.published_at > 7.days.ago)
    #
    # Due to the construction of the query, there will be one entry.
    # Furthermore, we need to first convert to an array then call
    # `.first`.  The ActiveRecord query handler is ill-prepared to
    # call "first" on this.
    score_attributes = Article.cached_tagged_with(name)
      .where("articles.published_at > ?", 7.days.ago)
      .select("(SUM(comments_count) * 14 + SUM(score)) AS partial_score, COUNT(id) AS article_count")
      .to_a
      .first

    # The busiest tags (many recent articles * a large taggings_count) can
    # exceed the integer column, which would raise ActiveModel::RangeError on
    # save, so cap the score at the column's limits.
    self.hotness_score = (
      score_attributes.partial_score.to_i +
      (score_attributes.article_count.to_i * ((taggings_count + 6) / 2))
    ).clamp(HOTNESS_SCORE_RANGE)
  end

  def bust_cache
    Tags::BustCacheWorker.perform_async(name)
    Rails.cache.delete("view-helper-#{name}/tag_colors")
    clear_flare_tag_cache if (destroyed? && flare_tag?) || flare_tag_cache_invalidated?
  end

  def flare_tag?
    Constants::Tags::FLARE_TAG_NAMES.include?(name) ||
      Constants::Tags::FLARE_TAG_NAMES.include?(name_before_last_save) ||
      (defined?(FlareTag) && FlareTag::FLARE_TAG_IDS_HASH.value?(id))
  end

  def flare_tag_cache_invalidated?
    flare_tag? && (saved_change_to_name? || saved_change_to_bg_color_hex? || saved_change_to_text_color_hex?)
  end

  def clear_flare_tag_cache
    FlareTag.clear_cache!
  end

  # Edge-cached tag lists (e.g. /api/tags, or a ?name= lookup that found
  # nothing) carry only the table key, so a new tag must purge it.
  def purge_tag_lists
    EdgeCache::PurgeByKey.call(table_key)
  end

  def resolve_pending_liquid_embed_references
    return if name.blank?

    normalized_name = name.downcase
    updated = LiquidEmbedReference
      .where(tag_name: "feed", referenced_id: nil, referenced_type: [nil, "Tag"], url: [name, normalized_name].uniq)
      .update_all(referenced_type: "Tag", referenced_id: id, url: normalized_name)
    LiquidEmbedReference.bust_feed_targets_cache! if updated.positive?
  end

  def validate_alias_for
    return if Tag.exists?(name: alias_for)

    errors.add(:tag, I18n.t("models.tag.alias_for"))
  end

  def pound_it
    text_color_hex&.prepend("#") unless text_color_hex&.starts_with?("#") || text_color_hex.blank?
    bg_color_hex&.prepend("#") unless bg_color_hex&.starts_with?("#") || bg_color_hex.blank?
  end

  def mark_as_updated
    self.updated_at = Time.current # Acts-as-taggable didn't come with this by default
  end

  def update_suggested_tags
    Settings::General.suggested_tags = Tag.suggested_for_onboarding.pluck(:name).join(",")
  end

  def self.ransackable_attributes(auth_object = nil)
    ["alias_for", "badge_id", "bg_color_hex", "category", "context_note_instructions", "created_at", "hotness_score", "id", "id_value", "keywords_for_search", "name", "pretty_name", "profile_image", "requires_approval", "rules_html", "rules_markdown", "short_summary", "social_image", "social_preview_template", "submission_template", "suggested", "supported", "taggings_count", "text_color_hex", "updated_at", "wiki_body_html", "wiki_body_markdown"]
  end

  def self.ransackable_associations(auth_object = nil)
    ["badge", "articles", "billboards", "subforem_relationships", "trends"]
  end
end
