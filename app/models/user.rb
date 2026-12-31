class User < ApplicationRecord
  resourcify
  rolify after_add: :update_user_roles_cache, after_remove: :update_user_roles_cache

  include CloudinaryHelper

  include Images::Profile.for(:profile_image_url)
  include AlgoliaSearchable
  include Trackable

  # NOTE: we are using an inline module to keep profile related things together.
  concerning :Profiles do
    included do
      has_one :profile, dependent: :delete

      delegate :social_image, to: :profile, allow_nil: true

      # NOTE: There are rare cases were we want to skip this callback, primarily
      # in tests. `skip_callback` modifies global state, which is not thread-safe
      # and can cause hard to track down bugs. We use an instance-level attribute
      # instead. See `spec/factories/profiles.rb` for an example.
      attr_accessor :_skip_creating_profile

      # All new users should automatically have a profile
      after_create_commit unless: :_skip_creating_profile do
        Profile.find_or_create_by(user: self)
      rescue ActiveRecord::RecordNotUnique
        Rails.logger.warn("Profile already exists for user #{id}")
      end
    end
  end

  include StringAttributeCleaner.nullify_blanks_for(:email)

  extend UniqueAcrossModels
  USERNAME_MAX_LENGTH = 30

  RECENTLY_ACTIVE_LIMIT = 10_000

  # Moderation role changes emit dedicated events so Core can scope the DEV
  # newsletter and prune bot Customer.io profiles. Suspension is moderation,
  # not consent withdrawal — Core never flips its global unsubscribe on these.
  # See the add_role/remove_role overrides in the Trackable section below.
  MODERATION_ROLE_EVENTS = {
    added: { "suspended" => "user_suspended", "spam" => "user_spam_flagged" },
    removed: { "suspended" => "user_unsuspended", "spam" => "user_spam_unflagged" }
  }.freeze

  # Roles MLH Core counts toward a person's trust: DEV++ (base_subscriber),
  # moderators, and the community leaders who give out gems. Any change to the
  # set a user holds emits user_roles_updated carrying the whole set, so Core
  # can apply each reading on its own however events arrive.
  CORE_TRUST_ROLES = %w[base_subscriber trusted tag_moderator super_moderator subforem_moderator
                        community_leader_level_1 community_leader_level_2].freeze

  # Column changes that must reach MLH Core: deliberate profile edits, the
  # actual email swap (Devise reconfirmable lands it outside any profile
  # edit), email confirmation, and invited accounts completing registration.
  SYNC_TRIGGER_KEYS = %w[profile_updated_at email confirmed_at registered].freeze

  # Activity timestamps that mean "this person used DEV" — advancing any of
  # them emits a throttled user_engaged so Core keeps engaged_at fresh for
  # accounts that never edit their profile.
  ACTIVITY_TIMESTAMP_KEYS = %w[current_sign_in_at last_sign_in_at last_presence_at last_reacted_at
                               last_followed_at last_comment_at last_article_at].freeze
  ENGAGEMENT_EMIT_INTERVAL = 1.week

  enum :type_of, { member: 0, community_bot: 1, member_bot: 2 }
  enum :current_subscriber_status, { not_subscribed: 0, free_subscription: 1, trial_subscription: 2,
                                     paying_subscription: 3 }

  attr_accessor :scholar_email, :new_note, :note_for_current_role, :user_status, :merge_user_id,
                :add_credits, :remove_credits, :add_org_credits, :remove_org_credits, :ip_address,
                :current_password, :custom_invite_subject, :custom_invite_message, :custom_invite_footnote

  acts_as_followable
  acts_as_follower

  has_one :notification_setting, class_name: "Users::NotificationSetting",
                                 dependent: :delete, inverse_of: :user
  has_one :onboarding_checklist, dependent: :delete
  has_one :setting, class_name: "Users::Setting", dependent: :delete

  has_many :affected_feedback_messages, class_name: "FeedbackMessage",
                                        inverse_of: :affected, foreign_key: :affected_id, dependent: :nullify
  has_many :ahoy_events, class_name: "Ahoy::Event", dependent: :delete_all
  has_many :scheduled_automations, dependent: :destroy
  has_many :ahoy_visits, class_name: "Ahoy::Visit", dependent: :delete_all
  has_many :api_secrets, dependent: :delete_all
  has_many :flag_appeals, dependent: :destroy
  has_many :agent_sessions, dependent: :destroy
  has_many :articles, dependent: :destroy
  has_many :event_signups, dependent: :destroy
  has_many :signed_up_events, through: :event_signups, source: :event
  has_many :event_speakers
  has_many :ai_audits, foreign_key: :affected_user_id, inverse_of: :affected_user, dependent: :nullify
  has_many :audit_logs, dependent: :nullify
  has_many :authored_notes, inverse_of: :author, class_name: "Note", foreign_key: :author_id, dependent: :delete_all
  has_many :badge_achievements, dependent: :delete_all
  has_many :badge_achievements_rewarded, class_name: "BadgeAchievement", foreign_key: :rewarder_id,
                                         inverse_of: :rewarder, dependent: :nullify
  has_many :badges, through: :badge_achievements
  has_many :banished_users, class_name: "BanishedUser", foreign_key: :banished_by_id,
                            inverse_of: :banished_by, dependent: :nullify
  has_many :blocked_blocks, class_name: "UserBlock", foreign_key: :blocked_id,
                            inverse_of: :blocked, dependent: :delete_all
  has_many :blocker_blocks, class_name: "UserBlock", foreign_key: :blocker_id,
                            inverse_of: :blocker, dependent: :delete_all
  has_many :co_author_invitations, dependent: :destroy
  has_many :collections, dependent: :destroy
  has_many :comments, dependent: :destroy
  has_many :concept_accesses, dependent: :delete_all
  has_many :accessible_concepts, through: :concept_accesses, source: :concept
  has_many :created_podcasts, class_name: "Podcast", foreign_key: :creator_id, inverse_of: :creator, dependent: :nullify
  has_many :draft_audience_segments, class_name: "AudienceSegment", foreign_key: :draft_author_id,
                                     inverse_of: :draft_author, dependent: :nullify
  has_many :draft_surveys, class_name: "Survey", foreign_key: :draft_author_id, inverse_of: :draft_author, dependent: :nullify
  has_many :credits, dependent: :destroy
  has_many :discussion_locks, dependent: :delete_all, inverse_of: :locking_user, foreign_key: :locking_user_id
  has_many :billboard_events, dependent: :nullify
  has_many :email_authorizations, dependent: :delete_all
  has_many :email_messages, class_name: "Ahoy::Message", dependent: :destroy
  has_many :feed_events, dependent: :nullify
  has_many :feed_import_logs, class_name: "Feeds::ImportLog", dependent: :delete_all
  has_many :feed_sources, class_name: "Feeds::Source", dependent: :delete_all
  has_many :lead_submissions, dependent: :destroy
  has_many :field_test_memberships, class_name: "FieldTest::Membership", as: :participant, dependent: :destroy
  # Consider that we might be able to use dependent: :delete_all as the GithubRepo busts the user cache
  has_many :github_repos, dependent: :destroy
  has_many :html_variants, dependent: :destroy
  has_many :identities, dependent: :delete_all
  has_many :identities_enabled, -> { enabled }, class_name: "Identity", inverse_of: false
  has_many :listings, dependent: :destroy
  has_many :mentions, dependent: :delete_all
  has_many :notes, as: :noteable, inverse_of: :noteable, dependent: :delete_all
  has_many :notification_subscriptions, dependent: :delete_all
  has_many :notifications, dependent: :delete_all
  has_many :offender_feedback_messages, class_name: "FeedbackMessage",
                                        inverse_of: :offender, foreign_key: :offender_id, dependent: :nullify
  has_many :organization_memberships, dependent: :delete_all
  has_many :organizations, through: :organization_memberships
  has_many :pages, dependent: :destroy
  # we keep page views as they belong to the article, not to the user who viewed it
  has_many :page_views, dependent: :nullify
  has_many :podcast_episode_appearances, dependent: :delete_all, inverse_of: :user
  has_many :podcast_episodes, through: :podcast_episode_appearances, source: :podcast_episode
  has_many :podcast_ownerships, dependent: :delete_all, inverse_of: :owner
  has_many :podcasts_owned, through: :podcast_ownerships, source: :podcast
  has_many :poll_skips, dependent: :delete_all
  has_many :poll_votes, dependent: :delete_all
  has_many :poll_text_responses, dependent: :delete_all
  has_many :survey_completions, dependent: :destroy
  has_many :profile_pins, as: :profile, inverse_of: :profile, dependent: :delete_all
  has_many :segmented_users, dependent: :destroy
  has_many :audience_segments, through: :segmented_users
  has_many :recommended_articles_lists, dependent: :destroy

  # we keep rating votes as they belong to the article, not to the user who viewed it
  has_many :rating_votes, dependent: :nullify

  has_many :reactions, dependent: :destroy
  has_many :reporter_feedback_messages, class_name: "FeedbackMessage",
                                        inverse_of: :reporter, foreign_key: :reporter_id, dependent: :nullify
  has_many :response_templates, inverse_of: :user, dependent: :delete_all
  has_many :source_authored_user_subscriptions, class_name: "UserSubscription",
                                                foreign_key: :author_id, inverse_of: :author, dependent: :destroy
  has_many :subscribed_to_user_subscriptions, class_name: "UserSubscription",
                                              foreign_key: :subscriber_id, inverse_of: :subscriber, dependent: :destroy
  has_many :subscribers, through: :source_authored_user_subscriptions, dependent: :destroy
  has_many :tweets, dependent: :nullify
  has_many :devices, dependent: :delete_all
  # languages that user undestands
  has_many :languages, class_name: "UserLanguage", inverse_of: :user, dependent: :delete_all
  has_many :user_visit_contexts, dependent: :delete_all
  has_one :user_activity, dependent: :delete

  has_many :favorited_articles, class_name: "Article", foreign_key: :favorited_by_user_id,
                                inverse_of: :favorited_by_user, dependent: :nullify
  has_many :favorited_comments, class_name: "Comment", foreign_key: :favorited_by_user_id,
                                inverse_of: :favorited_by_user, dependent: :nullify
  has_many :article_notices, as: :owner, dependent: :destroy

  def cached_recent_user_ids
    Rails.cache.fetch("user-#{id}/recent_users", expires_in: 5.minutes) do
      user_activity&.recent_users || []
    end
  end

  mount_uploader :profile_image, ProfileImageUploader

  devise :invitable, :omniauthable, :registerable, :database_authenticatable, :confirmable, :rememberable,
         :recoverable, :lockable, :trackable

  validates :articles_count, presence: true
  validates :badge_achievements_count, presence: true
  validates :blocked_by_count, presence: true
  validates :blocking_others_count, presence: true
  validates :comments_count, presence: true
  validates :credits_count, presence: true
  validates :email, length: { maximum: 254 }, allow_nil: true
  validates :email, email: { mode: :strict }, allow_nil: true, if: :email_changed?
  validate :reject_encoded_word_email, if: -> { email.present? }
  validates :email, uniqueness: { allow_nil: true, case_sensitive: false }, if: :email_changed?
  validates :following_orgs_count, presence: true
  validates :following_tags_count, presence: true
  validates :following_users_count, presence: true
  validates :name, length: { in: 1..100 }, presence: true
  validates :password, length: { in: 8..100 }, allow_nil: true
  validates :rating_votes_count, presence: true
  validates :reactions_count, presence: true
  validates :sign_in_count, presence: true
  validates :spent_credits_count, presence: true
  validates :subscribed_to_user_subscriptions_count, presence: true
  validates :unspent_credits_count, presence: true
  validates :max_score, numericality: { greater_than_or_equal_to: 0 }
  validates :reputation_modifier, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 5 },
                                  presence: true

  # add validators for provider related usernames
  Authentication::Providers.username_fields.each do |username_field|
    # make sure usernames are not empty string, to be able to use the database unique index
    clean_provider_username = proc do |record|
      cleaned_username = record.attributes[username_field.to_s].presence
      record.assign_attributes(username_field => cleaned_username)
    end
    before_validation clean_provider_username

    validates username_field, uniqueness: { allow_nil: true }, if: :"#{username_field}_changed?"
  end

  validate :non_banished_username, if: :username_changed?

  unique_across_models :username, length: { in: 2..USERNAME_MAX_LENGTH }

  validate :can_send_confirmation_email
  validate :update_rate_limit
  # NOTE: when updating the password on a Devise enabled model, the :encrypted_password
  # field will be marked as dirty, not :password.
  validate :password_matches_confirmation, if: :encrypted_password_changed?

  alias_attribute :public_reactions_count, :reactions_count

  scope :eager_load_serialized_data, -> { includes(:roles) }
  scope :registered, -> { where(registered: true) }
  scope :email_eligible, lambda {
    if ENV["USE_BASE_EMAIL_ELIGIBLE_COLUMN"] == "true"
      where(base_email_eligible: true)
    else
      registered
        .joins(:notification_setting)
        .without_role(:suspended)
        .without_role(:spam)
        .where(notification_setting: { email_newsletter: true })
        .where.not(email: ["", nil])
        .where("users.score >= 0")
    end
  }
  scope :invited, -> { where(registered: false) }
  # Unfortunately pg_search's default SQL query is not performant enough in this
  # particular case (~ 500ms). There are multiple reasons:
  # => creates a complex query like `SELECT FROM users INNER JOIN users` to compute ranking.
  #    See https://github.com/Casecommons/pg_search/issues/292#issuecomment-202604151
  # => it concatenates the content of `name` and the content of `username` to match
  #    against the search term. By doing that, it can't use `tsvector` indexes correctly
  #
  # For these reasons we need to build a query manually using an `OR` condition,
  # thus allowing the database to use the indexes properly. With this the SQL time is ~ 8-10ms.
  #
  # NOTE: we can't use unaccent() on the `tsvector` document because `unaccent()` can't be
  # used in expression indexes as it's a mutable function and depends on server settings
  # => https://stackoverflow.com/a/11007216/4186181
  #
  scope :search_by_name_and_username, lambda { |term|
    term = term&.delete("\\") # prevents syntax error in tsquery
    return none if term.blank?

    where(
      sanitize_sql_array(
        [
          "to_tsvector('simple', coalesce(name::text, '')) @@ to_tsquery('simple', ? || ':*')",
          connection.quote(term),
        ],
      ),
    ).or(
      where(
        sanitize_sql_array(
          [
            "to_tsvector('simple', coalesce(username::text, '')) @@ to_tsquery('simple', ? || ':*')",
            connection.quote(term),
          ],
        ),
      ),
    )
  }

  scope :with_experience_level, lambda { |level = nil|
    includes(:setting).where("users_settings.experience_level": level)
  }

  scope :recently_active, lambda { |active_limit = RECENTLY_ACTIVE_LIMIT|
    order(updated_at: :desc).limit(active_limit)
  }

  scope :following_tags, lambda { |tags|
    tags = tags.delete(" ").split(",") if tags.is_a?(String)
    joins("INNER JOIN follows ON follows.follower_id = users.id AND follows.follower_type = 'User'")
      .joins("INNER JOIN tags ON tags.id = follows.followable_id AND follows.followable_type = 'ActsAsTaggableOn::Tag'")
      .where(tags: { name: tags })
      .distinct
  }

  scope :community_bots_for_subforem, lambda { |subforem_id|
    where(type_of: :community_bot, onboarding_subforem_id: subforem_id)
  }
  scope :above_average, lambda {
    where(
      articles_count: average_articles_count..,
      comments_count: average_comments_count..,
    )
  }
  scope :community_leaders, lambda {
    joins(:roles).where(roles: { name: CommunityLeaders::ROLES.map(&:to_s) }).distinct
  }

  before_validation :downcase_email

  # make sure usernames are not empty, to be able to use the database unique index
  before_validation :set_username
  before_create :create_users_settings_and_notification_settings_records
  after_update :refresh_auto_audience_segments
  after_update :sync_embed_page_slugs, if: :saved_change_to_username?
  after_update :create_email_change_note, if: :saved_change_to_unconfirmed_email?
  after_update :create_password_change_note, if: :saved_change_to_encrypted_password?
  before_destroy :remove_from_mailchimp_newsletters, prepend: true
  before_destroy :destroy_follows, prepend: true
  before_destroy :reset_event_speakers

  after_create_commit :send_welcome_notification
  after_create_commit :create_onboarding_checklist
  after_create_commit :bust_legacy_username_redirect_cache

  after_save :sync_base_email_eligible!, if: lambda {
                                               saved_changes.key?(:email) || saved_changes.key?(:registered) || saved_changes.key?(:score)
                                             }
  after_save :create_conditional_autovomits
  after_save :generate_social_images
  after_commit :subscribe_to_mailchimp_newsletter
  after_commit :bust_profile_identity_cache, on: :update, if: :profile_identity_changed_for_cache?
  after_commit :bust_profile_details_cache, on: :update, if: :profile_details_changed_for_cache?
  after_commit :bust_profile_image_cache, on: :update, if: :profile_image_changed_for_cache?
  after_commit :enqueue_profile_spam_check, on: :update, if: :name_contains_spam_trigger_terms?
  after_commit :revoke_auth_tokens_on_password_change, on: :update, if: :saved_change_to_encrypted_password?
  after_commit :invalidate_admin_stats_day_on_registration, on: :update, if: :saved_change_to_registered?

  def self.average_articles_count
    Rails.cache.fetch("established_user_article_count", expires_in: 1.day) do
      unscoped { where(articles_count: 1..).average(:articles_count) || average(:articles_count) } || 0.0
    end
  end

  def self.average_comments_count
    Rails.cache.fetch("established_user_comment_count", expires_in: 1.day) do
      unscoped { where(comments_count: 1..).average(:comments_count) || average(:comments_count) } || 0.0
    end
  end

  def self.staff_account
    staff_id = Settings::Community.staff_user_id
    return if staff_id.blank?

    RequestStore.fetch(:"staff_account_user_#{staff_id}") do
      find_by(id: staff_id)
    end
  end

  def self.mascot_account
    find_by(id: Settings::General.mascot_user_id)
  end

  def self.for_username_or_legacy(username)
    find_by(username: username) || for_legacy_username(username)
  end

  def self.for_legacy_username(username)
    find_by(old_username: username) || find_by(old_old_username: username)
  end

  def self.ransackable_attributes(auth_object = nil)
    ["agent_sessions_count", "apple_username", "articles_count", "badge_achievements_count", "base_email_eligible", "blocked_by_count", "blocking_others_count", "checked_code_of_conduct", "checked_terms_and_conditions", "comments_count", "confirmation_sent_at", "confirmed_at", "created_at", "credits_count", "current_sign_in_at", "current_subscriber_status", "email", "export_requested", "exported_at", "facebook_username", "failed_attempts", "feed_fetched_at", "following_orgs_count", "following_tags_count", "following_users_count", "forem_username", "github_repos_updated_at", "github_username", "google_oauth2_created_at", "google_oauth2_username", "id", "id_value", "invitation_accepted_at", "invitation_created_at", "invitation_limit", "invitation_sent_at", "invitations_count", "invited_by_id", "invited_by_type", "last_article_at", "last_comment_at", "last_followed_at", "last_moderation_notification", "last_notification_activity", "last_onboarding_page", "last_presence_at", "last_reacted_at", "last_sign_in_at", "latest_article_updated_at", "locked_at", "max_score", "mlh_username", "name", "old_old_username", "old_username", "onboarding_package_requested", "onboarding_subforem_id", "organization_info_updated_at", "payment_pointer", "profile_image", "profile_updated_at", "public_reactions_count", "rating_votes_count", "reactions_count", "registered", "registered_at", "reputation_modifier", "reset_password_sent_at", "saw_onboarding", "score", "sign_in_count", "sign_in_token_sent_at", "signup_cta_variant", "spent_credits_count", "stripe_id_code", "subscribed_to_user_subscriptions_count", "twitter_username", "type_of", "unconfirmed_email", "unspent_credits_count", "updated_at", "username"]
  end

  def self.ransackable_associations(auth_object = nil)
    ["roles", "profile", "setting", "notification_setting"]
  end

  def good_standing_followers_count
    cache_key = "#{cache_key_with_version}/good_standing_followers_count"
    Rails.cache.fetch(cache_key, expires_in: 24.hours) do
      # follower_id is unique per followable here, so COUNT(DISTINCT follower_id) equals
      # COUNT(DISTINCT id) but can be served by an index-only scan on
      # index_follows_on_followable_and_follower instead of fetching every follows heap row.
      Follow.non_suspended("User", id).count(:follower_id)
    end
  end

  def tag_line
    profile.summary
  end

  def twitter_url
    "https://twitter.com/#{twitter_username}" if twitter_username.present?
  end

  def github_url
    "https://github.com/#{github_username}" if github_username.present?
  end

  def set_remember_fields
    self.remember_token ||= self.class.remember_token if respond_to?(:remember_token)
    self.remember_created_at ||= Time.now.utc
  end

  # Read `first_user` before saving the new user: on a fresh database the
  # setting falls back to `!User.exists?`, which is false once this user exists.
  # The value is only a hint; Users::ClaimFirstUser re-checks it under a lock
  # so that at most one signup gets the first-user roles.
  def set_initial_roles!(first_user: Settings::General.waiting_on_first_user)
    # Avoid overwriting roles for users who already exist but are e.g. logging in
    # through a new identity provider
    return unless valid? && previously_new_record?
    return if first_user && Users::ClaimFirstUser.call(self)

    # Otherwise just leave the new user in good standing
    add_role(:limited) if Settings::Authentication.limit_new_users?
  end

  def author_trust_score
    case score.to_i
    when -Float::INFINITY...25 then 0
    when 25...75 then 1
    when 75...175 then 2
    when 175...300 then 3
    else 4
    end
  end

  def calculate_score
    # User score is used to mitigate spam by reducing visibility of flagged users
    # It can generally be used as a baseline for affecting certain functionality which
    # relies on trust gray area.

    # Current main use: If score is below zero, the user's profile page will render noindex
    # meta tag. This is a subtle anti-spam mechanism.

    # It can be changed as frequently as needed to do a better job reflecting its purpose
    # Changes should generally keep the score within the same order of magnitude so that
    # mass re-calculation is needed.
    user_reaction_points = new_record? ? 0 : Reaction.user_vomits.where(reactable_id: id).sum(:points)
    calculated_score = (badge_achievements_count * 10) + user_reaction_points
    calculated_score -= 500 if spam? || suspended?

    if new_record?
      self.score = calculated_score
      sync_base_email_eligible!
    else
      update_column(:score, calculated_score)
      sync_base_email_eligible!
      class_name = self.class.name
      target_user_id = id
      ActiveRecord.after_all_transactions_commit do
        AlgoliaSearch::SearchIndexWorker.perform_async(class_name, target_user_id, false)
      end
    end
  end

  def path
    "/#{username}"
  end

  # NOTE: This method is only used in the EmailDigestArticleCollector and does
  # not perform particularly well. It should most likely not be used in other
  # parts of the app.
  def followed_articles
    relation = Article
    if cached_antifollowed_tag_names.any?
      relation = relation.not_cached_tagged_with_any(cached_antifollowed_tag_names)
    end

    relation
      .cached_tagged_with_any(cached_followed_tag_names)
      .unscope(:select)
      .union(Article.where(user_id: cached_following_users_ids))
  end

  def cached_followed_tag_names_or_recent_tags
    followed_tags = cached_followed_tag_names
    return followed_tags if followed_tags.any?

    ### pluck cached_tag_list for articles with most recent page views. Page views have a user_id and article_id
    ### cached_tag_list is a comma-separated string of tag names on the article

    cached_recent_pageview_article_ids = page_views.order("created_at DESC").limit(6).pluck(:article_id)
    tags = Article.where(id: cached_recent_pageview_article_ids).pluck(:cached_tag_list)
      .map { |list| list.to_s.split(", ") }
      .flatten.uniq.reject(&:empty?)
    tags + %w[career productivity ai git] # These are highly DEV-specific. Should be refactored later to be config'd
  end

  def cached_following_users_ids
    cache_key = "user-#{id}-#{formatted_last_followed_at}-#{following_users_count}/following_users_ids"
    begin
      Timeout.timeout(0.05) do
        Rails.cache.fetch(cache_key, expires_in: 12.hours) do
          Follow.follower_user(id).limit(150).pluck(:followable_id)
        end
      end
    rescue Timeout::Error
      []
    end
  end

  def cached_following_organizations_ids
    cache_key = "user-#{id}-#{formatted_last_followed_at}-#{following_orgs_count}/following_organizations_ids"
    begin
      Timeout.timeout(0.05) do
        Rails.cache.fetch(cache_key, expires_in: 12.hours) do
          Follow.follower_organization(id).limit(150).pluck(:followable_id)
        end
      end
    rescue Timeout::Error
      []
    end
  end

  def cached_following_podcasts_ids
    cache_key = "#{cache_key_with_version}/following_podcasts_ids"
    Rails.cache.fetch(cache_key, expires_in: 12.hours) do
      Follow.follower_podcast(id).pluck(:followable_id)
    end
  end

  def cached_reading_list_article_ids
    Rails.cache.fetch("reading_list_ids_of_articles_#{id}_#{public_reactions_count}_#{last_reacted_at}_#{RequestStore.store[:subforem_id]}") do
      # Only read alltime_reading_list_articles instead of hydrating the full user_activities row
      # (which carries the 768-dim interest_embedding vector and 10 other JSONB columns).
      activity_ids = if association(:user_activity).loaded?
                       user_activity&.alltime_reading_list_articles
                     else
                       UserActivity.where(user_id: id).pick(:alltime_reading_list_articles)
                     end
      ids = activity_ids.presence || begin
        # Order by `(created_at + INTERVAL '0 seconds') DESC` so high-volume accounts in
        # `pg_stats.most_common_vals` use `index_reactions_on_user_id_reactable_id_reactable_type_category`
        # + Sort instead of a backward scan across the full `index_reactions_on_created_at` index on LIMIT 1000.
        readinglist_ids = Reaction.readinglist_for_user(self)
          .order(Arel.sql("reactions.created_at + INTERVAL '0 seconds' DESC"))
          .limit(1000)
          .pluck(:reactable_id)
        if readinglist_ids.empty?
          []
        else
          readinglist_ids & Article.published.from_subforem.where(id: readinglist_ids).ids
        end
      end
      ids.first(1000)
    end
  end

  def self.preload_cached_role_names(users)
    candidates = users.compact.reject { |u| u.id.nil? || u.association(:roles).loaded? }
    return if candidates.empty?

    users_by_key = candidates.group_by { |u| "user-#{u.id}/role_names" }
    names_by_key = Rails.cache.read_multi(*users_by_key.keys)
    missing_keys = users_by_key.keys - names_by_key.keys
    if missing_keys.any?
      missing_ids = missing_keys.map { |key| users_by_key[key].first.id }
      by_user_id = Hash.new { |hash, user_id| hash[user_id] = [] }
      Role.joins("INNER JOIN users_roles ON users_roles.role_id = roles.id")
        .where(users_roles: { user_id: missing_ids })
        .pluck(Arel.sql("users_roles.user_id"), :name)
        .each { |user_id, role_name| by_user_id[user_id] << role_name }

      computed = missing_keys.index_with { |key| by_user_id[users_by_key[key].first.id] }
      Rails.cache.write_multi(computed, expires_in: 200.hours)
      names_by_key.merge!(computed)
    end

    users_by_key.each do |key, group|
      role_names = names_by_key[key] || []
      group.each { |user| user.instance_variable_set(:@preloaded_cached_role_names, role_names) }
    end
  end

  def cached_role_names
    return roles.map(&:name) if association(:roles).loaded?
    return @preloaded_cached_role_names if defined?(@preloaded_cached_role_names) && !@preloaded_cached_role_names.nil?
    if defined?(@cached_role_names) && @cached_role_names && Rails.cache.is_a?(ActiveSupport::Cache::NullStore)
      return @cached_role_names
    end

    cache_key = "user-#{id}/role_names"
    result = Rails.cache.fetch(cache_key, expires_in: 200.hours) do
      roles.pluck(:name)
    end
    @cached_role_names = result if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)
    result
  end

  def reload(*args)
    @cached_role_names = nil
    @preloaded_cached_role_names = nil
    super
  end

  def cached_base_subscriber?
    cached_role_names.include?("base_subscriber")
  end

  def cached_community_leader?
    role_names = cached_role_names
    CommunityLeaders::ROLES.any? { |role| role_names.include?(role.to_s) }
  end

  # Fast negative path via cached_role_names so non-suspended users never hit the database,
  # paired with an authoritative role check when the cache reports "suspended" so a lifted
  # suspension is never shown stale UI.
  def actively_suspended?
    return false unless cached_role_names.include?("suspended")
    return true if suspended?

    @cached_role_names = nil
    @preloaded_cached_role_names = nil
    Rails.cache.delete("user-#{id}/role_names")
    false
  end

  def actively_spam_or_suspended?
    return false unless (cached_role_names & %w[spam suspended]).any?
    return true if spam_or_suspended?

    @cached_role_names = nil
    @preloaded_cached_role_names = nil
    Rails.cache.delete("user-#{id}/role_names")
    false
  end

  def processed_website_url
    profile.website_url.to_s.strip if profile.website_url.present?
  end

  def remember_me
    true
  end

  def cached_followed_tag_names
    cache_name = "user-#{id}-#{following_tags_count}-#{formatted_last_followed_at}-x/followed_tag_names"
    Rails.cache.fetch(cache_name, expires_in: 24.hours) do
      Tag.followed_by(self).pluck(:name)
    end
  end

  def cached_antifollowed_tag_names
    cache_name = "user-#{id}-#{following_tags_count}-#{formatted_last_followed_at}/antifollowed_tag_names"
    Rails.cache.fetch(cache_name, expires_in: 24.hours) do
      Tag.antifollowed_by(self).pluck(:name)
    end
  end

  def cached_languages
    cache_name = "user-#{id}/languages"
    Rails.cache.fetch(cache_name, expires_in: 24.hours) do
      languages.pluck(:language)
    end
  end

  def refresh_auto_audience_segments
    if ENV["ENABLE_REFRESH_SEGMENT_WORKERS"]  == "true"
      SegmentedUserRefreshWorker.perform_async(id)
    end
  end

  ##############################################################################
  #
  # Heads Up: Start Authorization Refactor
  #
  ##############################################################################
  #
  # What's going on here?  First, I'm wanting to encourage folks to
  # not call these methods directly.  Instead I want to get all of
  # these method calls in a single location so we can begin to analyze
  # the behavior.

  # @api private
  #
  # The method originally comes from the Rollify gem.  Please don't
  # call it from controllers or views.  Favor `user.tech_admin?` over
  # `user.has_role?(:tech_admin)`.
  #
  # @see Authorizer for further discussion.
  private :has_role?

  ##
  # @api private
  #
  # The method originally comes from the Rollify gem.  Please don't
  # call it from controllers or views.  Favor `user.admin?` over
  # `user.has_any_role?(:admin)`.
  #
  # @see Authorizer for further discussion.
  private :has_any_role?

  ##
  # @api private
  #
  # This is a refactoring step to help move the role questions out of the user object.
  #
  # @see https://github.com/forem/forem/issues/15624 for more discussion.
  def authorizer
    @authorizer ||= Authorizer.for(user: self)
  end

  # My preference is to go with:
  #
  #   `Authorize.for(user: user, to: <action>, on: <subject>)`
  #
  # However, this is a refactor, and its goal is to reduce the direct
  # calls to user.<role question>.
  delegate(
    :admin?,
    :administrative_access_to?,
    :any_admin?,
    :auditable?,
    :banished?,
    :comment_suspended?,
    :community_leader?,
    :community_leader_level_1?,
    :community_leader_level_2?,
    :limited?,
    :creator?,
    :has_trusted_role?,
    :super_moderator?,
    :podcast_admin_for?,
    :restricted_liquid_tag_for?,
    :single_resource_admin_for?,
    :sub_permission?,
    :subforem_moderator?,
    :super_admin?,
    :support_admin?,
    :suspended?,
    :spam?,
    :spam_or_suspended?,
    :tag_moderator?,
    :tech_admin?,
    :trusted?,
    :user_subscription_tag_available?,
    :vomited_on?,
    :warned?,
    :base_subscriber?,
    :impending_base_subscriber_cancellation?,
    to: :authorizer,
  )
  alias suspended suspended?
  alias spam spam?
  ##############################################################################
  #
  # End Authorization Refactor
  #
  ##############################################################################

  # Admins who curate alongside the community are not metered, so they can keep
  # picking gems past the community leader allowance.
  #
  # @return [Boolean]
  def unlimited_favorites?
    any_admin? && community_leader?
  end

  def favorite_base_allowance
    return Float::INFINITY if unlimited_favorites?
    return Settings::UserExperience.community_leader_l2_favorite_allowance if community_leader_level_2?
    return Settings::UserExperience.community_leader_l1_favorite_allowance if community_leader_level_1?

    0
  end

  # How many favorites the user can make.
  #
  # @return [Integer, Float] Float::INFINITY when the user is not metered
  def favorite_allowance
    return Float::INFINITY if unlimited_favorites?
    return earned_favorites_count unless community_leader?

    # Community leader allowances refresh over the configured period
    window_start = Settings::UserExperience.community_leader_favorite_refresh_hours.hours.ago
    spent_this_period = favorited_articles.where(favorited_at: window_start..).count +
      favorited_comments.where(favorited_at: window_start..).count

    favorite_base_allowance - spent_this_period
  end

  # The remaining allowance as exposed to the client, where `nil` signals an
  # unlimited allowance so the front end can skip the counter.
  #
  # @return [Integer, nil]
  def favorite_allowance_for_client
    allowance = favorite_allowance
    allowance.finite? ? allowance : nil
  end

  # The name of the tags moderated by the user.
  #
  # @note This caches a relatively expensive query
  #
  # @return [Array<String>] an array of tag names
  #
  # @see #moderator_for_tags_not_cached
  def moderator_for_tags
    # With roles already loaded (e.g. AsyncInfo), a user holding no Tag-scoped tag_moderator
    # role moderates nothing, so skip the Redis round-trip (#moderator_for_tags_not_cached is [] too).
    return [] if roles_loaded_without?("tag_moderator", "Tag")

    Rails.cache.fetch("user-#{id}/moderator_for_tags", expires_in: 200.hours) do
      moderator_for_tags_not_cached
    end
  end

  # The name of the subforems moderated by the user.
  #
  # @note This caches a relatively expensive query
  #
  # @return [Array<String>] an array of subforem domains
  #
  # @see #moderator_for_subforems_not_cached
  def moderator_for_subforems
    return [] if roles_loaded_without?("subforem_moderator", "Subforem")

    Rails.cache.fetch("user-#{id}/moderator_for_subforems", expires_in: 200.hours) do
      moderator_for_subforems_not_cached
    end
  end

  # When you need the "up to the moment" names of the tags moderated
  # by the user, use this method.
  #
  # @return [Array<String>] an array of tag names
  def moderator_for_tags_not_cached
    tag_ids = roles.where(name: "tag_moderator", resource_type: "Tag").pluck(:resource_id)
    return Tag.with_role(:tag_moderator, self).pluck(:name) if tag_ids.include?(nil)
    return [] if tag_ids.empty?

    Tag.where(id: tag_ids).pluck(:name)
  end

  # When you need the "up to the moment" names of the subforems moderated
  # by the user, use this method.
  #
  # @return [Array<String>] an array of subforem domains
  def moderator_for_subforems_not_cached
    return [] if Subforem.disabled_by_env? || Subforem.cached_default_id.nil?

    if association(:roles).loaded?
      subforem_roles = roles.select { |role| role.name == "subforem_moderator" && role.resource_type == "Subforem" }
      return [] if subforem_roles.empty?

      subforem_ids = subforem_roles.map(&:resource_id)
      return Subforem.with_role(:subforem_moderator, self).pluck(:domain) if subforem_ids.include?(nil)

      domains_by_id = Subforem.cached_id_to_domain_hash
      return subforem_ids.filter_map { |id| domains_by_id[id] }
    end

    Subforem.with_role(:subforem_moderator, self).pluck(:domain)
  end

  def admin_organizations
    organizations.merge(OrganizationMembership.admin)
  end

  def member_organizations
    organizations.merge(OrganizationMembership.member)
  end

  def org_member?(organization)
    organization_memberships.member.exists?(organization: organization)
  end

  def org_admin?(organization)
    organization_memberships.admin.exists?(organization: organization)
  end

  def member_of_minimum_indexed_organization?
    organizations
      .merge(OrganizationMembership.active)
      .where("organizations.baseline_score > 0")
      .exists?
  end

  def block; end

  def all_blocked_by
    UserBlock.where(blocked_id: id)
  end

  def blocking?(blocked_id)
    UserBlock.blocking?(id, blocked_id)
  end

  def blocked_by?(blocker_id)
    UserBlock.blocking?(blocker_id, id)
  end

  def non_banished_username
    candidates = ([username&.downcase] + banished_provider_username_candidates).compact_blank.uniq
    errors.add(:username, I18n.t("models.user.has_been_banished")) if BanishedUser.exists?(username: candidates)
  end

  def subscribe_to_mailchimp_newsletter
    return unless registered && email.present?
    return if Settings::General.mailchimp_api_key.blank?
    return if saved_changes.key?(:unconfirmed_email) && saved_changes.key?(:confirmation_sent_at)
    return unless saved_changes.key?(:email)

    Users::SubscribeToMailchimpNewsletterWorker.perform_async(id)
  end

  def profile_image_90
    profile_image_url_for(length: 90)
  end

  def profile_identity_record_key
    "#{record_key}/profile_identity"
  end

  def profile_details_record_key
    "#{record_key}/profile_details"
  end

  def profile_image_record_key
    "#{record_key}/profile_image"
  end

  def profile_cache_keys
    [profile_identity_record_key, profile_details_record_key, profile_image_record_key]
  end

  def profile_identity_cache_keys
    [profile_identity_record_key, profile_image_record_key]
  end

  def previous_username_paths
    [old_username, old_old_username].compact_blank.uniq.reject { |name| name == username }.map { |name| "/#{name}" }
  end

  def profile_cache_bust_paths
    ([path, "/profile_preview_cards/#{id}", "/api/users/#{id}"] + previous_username_paths).uniq
  end

  def remove_from_mailchimp_newsletters
    return if email.blank?
    return if Settings::General.mailchimp_api_key.blank?

    Mailchimp::Bot.new(self).remove_from_mailchimp
  end

  def enough_credits?(num_credits_needed)
    credits.unspent.size >= num_credits_needed
  end

  def receives_follower_email_notifications?
    email.present? && notification_setting.subscribed_to_email_follower_notifications?
  end

  def authenticated_through?(provider_name)
    return false unless Authentication::Providers.available?(provider_name)
    return false unless Authentication::Providers.enabled?(provider_name)

    identities_enabled.exists?(provider: provider_name)
  end

  def authenticated_with_all_providers?
    # ga_providers refers to Generally Available (not in beta)
    ga_providers = Authentication::Providers.enabled.reject { |sym| sym == :apple }
    enabled_providers = identities.pluck(:provider).map(&:to_sym)
    (ga_providers - enabled_providers).empty?
  end

  def rate_limiter
    RateLimitChecker.new(self)
  end

  def flipper_id
    "User:#{id}"
  end

  def ordered_embed_pages
    pages.embed_html.order(:created_at, :id)
  end

  def embed_pages_enabled?
    FeatureFlag.enabled_for_user?(:user_embed_pages, self) || FeatureFlag.enabled?(:user_embed_pages, self)
  end

  def can_manage_embed_pages?
    registered? && !actively_spam_or_suspended? && !limited? && embed_pages_enabled?
  end

  def can_serve_embed_pages?
    registered? && !spam_or_suspended? && !limited? && embed_pages_enabled?
  end

  def reactions_to
    Reaction.for_user(self)
  end

  def last_activity
    return unless registered == true

    [registered_at, last_comment_at, last_article_at, latest_article_updated_at, last_reacted_at, profile_updated_at,
     last_moderation_notification, last_notification_activity].compact.max
  end

  def currently_following_tags
    Tag.followed_by(self)
  end

  def has_no_published_content?
    articles.published.from_subforem.empty? && comments_count.zero?
  end

  def send_magic_link!
    self.sign_in_token = SecureRandom.random_number(10**10).to_s.rjust(10, "0")
    self.sign_in_token_sent_at = Time.now.utc
    if save
      VerificationMailer.with(user_id: id).magic_link.deliver_now
    else
      errors.add(:email, "Error sending magic link")
      Rails.logger.error("Error sending magic link for user #{id}")
    end
  end

  def community_bot?
    type_of == "community_bot"
  end

  def member_bot?
    type_of == "member_bot"
  end

  def bot?
    community_bot? || member_bot?
  end

  def update_presence!
    return if last_presence_at.present? && last_presence_at > 1.hour.ago

    update_column(:last_presence_at, Time.current)
    # update_column bypasses callbacks, so the throttled engagement event that
    # enqueue_trackable_event_updated would fire has to be emitted explicitly.
    track_engagement!(last_presence_at)
  end

  def sync_base_email_eligible!(touch: false)
    # User is eligible if they are registered, have an email, are not suspended,
    # not marked as spam, have email_newsletter set to true, and their score is not below zero.
    is_eligible = registered? &&
      email.present? &&
      score.to_i >= 0 &&
      notification_setting&.email_newsletter? == true &&
      !spam_or_suspended?

    unless has_attribute?(:base_email_eligible) && self[:base_email_eligible] != is_eligible
      update_columns(updated_at: Time.current) if touch && !new_record?
      return
    end

    if new_record?
      self.base_email_eligible = is_eligible
    elsif touch
      update_columns(base_email_eligible: is_eligible, updated_at: Time.current)
    else
      update_column(:base_email_eligible, is_eligible)
    end
  end

  def formatted_last_followed_at
    return unless last_followed_at

    last_followed_at.respond_to?(:rfc3339) ? last_followed_at.rfc3339 : last_followed_at.to_s
  end

  # === Trackable (DEV → MLH Core user sync) ===
  # Emits user_created / user_updated to the Customer.io CDP so MLH Core can
  # link the DEV account (SocialProfiles::Dev) and record engagement.

  def trackable_user_ids
    [id]
  end

  # Curated payload — do NOT ship the full users row across the boundary.
  # String keys keep the job arguments JSON-safe for Sidekiq.strict_args!.
  # mlh_user_id is the Core user id from the mlh OAuth identity, letting Core
  # resolve deterministically instead of by email match.
  def trackable_payload
    {
      "id" => id, "username" => username, "email" => email, "name" => name,
      "registered_at" => registered_at&.iso8601,
      "confirmed_at" => confirmed_at&.iso8601,
      "mlh_user_id" => identities.where(provider: "mlh").pick(:uid)
    }.merge(trackable_email_consents).merge(Users::EmailFooterPayload.call(self))
  end

  # Current state of every email consent Core mirrors onto a Customer.io
  # subscription topic. The per-consent events on Users::NotificationSetting
  # only fire when someone toggles a setting, so seeding the state here is what
  # lets Core learn it for accounts that never touch their notification
  # settings. Keyed off the same map the events use so the two cannot drift.
  def trackable_email_consents
    setting = notification_setting
    Users::NotificationSetting::EMAIL_CONSENT_EVENTS.keys.to_h do |column|
      [column.to_s, setting&.public_send(column)]
    end
  end

  # Invited accounts (registered: false) have not consented to anything yet,
  # so their creation stays out of the sync; user_created fires from the
  # update path when registration completes.
  def enqueue_trackable_event_created
    return unless registered?

    enqueue_trackable_event("user_created")
  end

  # Emit only for changes Core consumes (SYNC_TRIGGER_KEYS): profile edits
  # touch profile_updated_at on every edit path (Users::Update, users#update),
  # so unrelated row churn (counters, score recalcs) does not emit. Activity
  # timestamp changes emit a throttled user_engaged instead.
  def enqueue_trackable_event_updated
    track_engagement
    return unless previous_changes.keys.intersect?(SYNC_TRIGGER_KEYS)

    if previous_changes.key?("registered")
      enqueue_trackable_event("user_created") if registered?
    else
      enqueue_trackable_event("user_updated")
    end
  end

  # At most one user_engaged per user per ENGAGEMENT_EMIT_INTERVAL — the
  # cache key throttles the frequent writers (presence pings, sign-ins) down
  # to what Core actually needs to keep engaged_at inside its activity
  # window. Moderated accounts stay silent so a pruned Customer.io profile
  # is not resurrected by their activity.
  def track_engagement
    changed_activity = previous_changes.slice(*ACTIVITY_TIMESTAMP_KEYS)
    return if changed_activity.empty?

    engaged_at = changed_activity.filter_map { |_key, (_old, new_value)| new_value }.max || Time.current
    track_engagement!(engaged_at)
  end

  # Emit a throttled user_engaged for a known activity timestamp. Callable from
  # paths that skip callbacks (e.g. update_presence!'s update_column write). The
  # throttle slot is claimed before the spam/suspended role query so hot presence
  # pings stay a single cache read.
  def track_engagement!(engaged_at)
    return unless engagement_emission_due?
    return if spam_or_suspended?

    track!("user_engaged", { "engaged_at" => engaged_at.iso8601 })
  end

  # Asks Core to give this person a full Customer.io profile before Forem emails them through it.
  # Core keeps some linked people out of Customer.io (pruned, or never synced), and a send keyed by
  # their Core id would mint a bare profile. Core no-ops for anyone already there, so each mlh
  # identity asks once: the claim is persisted on it, and a new link asks again.
  # A failure never stops the email, and releases the claim so the next send asks again.
  def request_customerio_profile
    return if trackable_events_skipped? || spam_or_suspended? || Trackable::Registry.active_names.empty?

    identity_id, uid, linked_at = identities.where(provider: "mlh", customerio_profile_requested_at: nil)
      .pick(:id, :uid, :updated_at)
    return unless identity_id
    return if identities.where(id: identity_id, uid: uid, customerio_profile_requested_at: nil)
      .update_all(customerio_profile_requested_at: Time.current).zero?

    claimed = true
    # Asked under the old cache throttle, about this same link; remove after 2027-01-18.
    return if linked_at < 30.days.ago && Rails.cache.exist?("customerio_profile_request:#{id}")

    track!("user_customerio_profile_requested")
  rescue StandardError => e
    Rails.error.report(e)
    release_customerio_profile_claim(identity_id, uid) if claimed
  end

  def release_customerio_profile_claim(identity_id, uid)
    identities.where(id: identity_id, uid: uid).update_all(customerio_profile_requested_at: nil)
  rescue StandardError => e
    Rails.error.report(e)
  end

  # Atomically claim the per-user throttle slot; the write only succeeds when no
  # unexpired key exists, so its truthy return doubles as the "due" signal and
  # concurrent writers cannot both emit inside the interval.
  def engagement_emission_due?
    Rails.cache.write("user_engaged_throttle:#{id}", true,
                      expires_in: ENGAGEMENT_EMIT_INTERVAL, unless_exist: true)
  end

  # Two gates: the admin master switch, then the per-account rollout flag.
  # The setting is resolved via the default subforem (like mailers do) because the
  # admin panel saves it subforem-scoped and callbacks may run without request context.
  def trackable_events_skipped?
    return true unless core_sync_eligible?

    super
  end

  # Whether this account is in the DEV -> Core sync at all. Core only links
  # (and pushes back an mlh identity for) accounts it hears about, so mail
  # held for an account outside the sync would wait for a link that never comes.
  def core_sync_eligible?
    # Bots (community_bot / member_bot) are not people; the Core backfill
    # excluded them and the live sync must too.
    member? &&
      Settings::General.customerio_cdp_enabled(subforem_id: Subforem.cached_default_id) &&
      FeatureFlag.enabled_for_user?(:dev_core_user_sync, self)
  end

  # User deletion / unlink is intentionally out of scope for the DEV → Core sync
  # (created + updated only), and the Core consumer does not handle deletes, so
  # suppress the concern's default user_destroyed emission.
  def enqueue_trackable_event_destroyed(*)
    nil
  end

  attr_accessor :skip_domain_detector_on_spam_role

  def add_role(role_name, resource = nil)
    event = moderation_role_event(role_name, :added, resource)
    already_had_role = event && has_role?(role_name)
    trust_roles = core_trust_role_names if core_trust_role_change?(role_name)
    result = super
    if event && !already_had_role
      ActiveRecord.after_all_transactions_commit { track!(event) }
    end
    track_core_trust_roles_change(trust_roles)
    result
  end

  def remove_role(role_name, resource = nil)
    event = moderation_role_event(role_name, :removed, resource)
    had_role = event && has_role?(role_name)
    trust_roles = core_trust_role_names if core_trust_role_change?(role_name)
    result = super
    if event && had_role
      ActiveRecord.after_all_transactions_commit { track!(event) }
    end
    track_core_trust_roles_change(trust_roles)
    result
  end

  # Emits user_roles_updated with the Core trust roles the user holds and when
  # they were read.
  def track_core_trust_roles!(snapshot = core_trust_roles_snapshot)
    return unless snapshot

    read_at, roles = snapshot
    track!("user_roles_updated", "dev_roles" => roles, "dev_roles_read_at" => read_at.iso8601(6))
  end

  def core_trust_role_names
    core_trust_roles_snapshot&.last
  end

  # The Core trust roles the user holds, read in one statement with the
  # database's start time for it. Every commit before that time is in the
  # reading, so Core can order readings from any process by it: a reading taken
  # before a revocation committed is always stamped earlier than the reading the
  # revocation publishes. Read past the query cache, which would otherwise hand
  # back an earlier reading with its earlier time. Nil once the user is gone.
  def core_trust_roles_snapshot
    held = roles.where(name: CORE_TRUST_ROLES).distinct.select(:name).reorder(:name)
    User.uncached do
      User.where(id: id).pick(Arel.sql("statement_timestamp()"), Arel.sql("ARRAY(#{held.to_sql})"))
    end
  end

  # Only global (non-resource-scoped) moderation roles emit.
  def moderation_role_event(role_name, direction, resource)
    return if resource.present? || !persisted?

    MODERATION_ROLE_EVENTS[direction][role_name.to_s]
  end

  def core_trust_role_change?(role_name)
    persisted? && CORE_TRUST_ROLES.include?(role_name.to_s)
  end

  # Once every open transaction commits, emits the trust roles held when they
  # differ from `before`, the set held before the change (nil when the change
  # could not alter it). Reading after commit keeps a rolled-back change from
  # ever being published.
  def track_core_trust_roles_change(before)
    return unless before

    ActiveRecord.after_all_transactions_commit do
      snapshot = core_trust_roles_snapshot
      track_core_trust_roles!(snapshot) if snapshot && snapshot.last != before
    end
  end
  private :enqueue_trackable_event_created, :enqueue_trackable_event_updated, :trackable_events_skipped?,
          :enqueue_trackable_event_destroyed, :moderation_role_event, :track_engagement, :track_engagement!,
          :engagement_emission_due?, :core_trust_role_change?, :track_core_trust_roles_change,
          :release_customerio_profile_claim

  # rubocop:disable Style/OptionHash
  def send_reset_password_instructions(opts = {})
    token = set_reset_password_token
    send_devise_notification(:reset_password_instructions, token, opts)
    token
  end
  # rubocop:enable Style/OptionHash

  # Drops a pending reconfirmation without touching the current address.
  # Returns the cancelled address, or nil when nothing was pending. Clears the
  # confirmation token so the link already emailed cannot finish the change.
  # The row lock is re-read inside the lock so a concurrent confirm cannot
  # apply an address this cancel already cleared, and a second cancel does not
  # record a second note.
  def cancel_pending_email_change!
    with_lock do
      pending = unconfirmed_email
      next if pending.blank?

      update_columns(
        unconfirmed_email: nil,
        confirmation_token: nil,
        confirmation_sent_at: nil,
        updated_at: Time.current,
      )
      pending
    end
  end

  protected

  # Send emails asynchronously
  # see https://github.com/heartcombo/devise#activejob-integration
  def send_devise_notification(notification, *args)
    message = devise_mailer.public_send(notification, self, *args)
    message.deliver_later
  end

  private

  def roles_loaded_without?(role_name, resource_type)
    association(:roles).loaded? &&
      roles.none? { |role| role.name == role_name && role.resource_type == resource_type }
  end

  def generate_social_images
    return if previously_new_record?

    if saved_change_to_attribute?(:name) || saved_change_to_attribute?(:profile_image)
      ActiveRecord.after_all_transactions_commit { Images::SocialImageWorker.perform_async(id, self.class.name) }
    elsif saved_change_to_attribute?(:username)
      if profile&.id
        profile_id = profile.id
        ActiveRecord.after_all_transactions_commit { Images::SocialImageWorker.perform_async(profile_id, "Profile") }
      else
        ActiveRecord.after_all_transactions_commit { Images::SocialImageWorker.perform_async(id, self.class.name) }
      end
    end
  end

  def create_users_settings_and_notification_settings_records
    self.setting = Users::Setting.create
    self.notification_setting = Users::NotificationSetting.create
  end

  def send_welcome_notification
    return unless (set_up_profile_broadcast = Broadcast.active.find_by(title: "Welcome Notification: set_up_profile"))

    Notification.send_welcome_notification(id, set_up_profile_broadcast.id)
  end

  def create_onboarding_checklist
    return unless Settings::General.display_sidebar_onboarding_checklist

    OnboardingChecklist.find_or_create_by(user: self)
  end

  def set_username
    self.username = username&.downcase.presence || generate_username
  end

  def auth_provider_usernames
    attributes
      .with_indifferent_access
      .slice(*Authentication::Providers.username_fields)
      .values.compact || []
  end

  def banished_provider_username_candidates
    return [] unless new_record?

    auth_provider_usernames.flat_map do |name|
      downcased = name.downcase
      [downcased, downcased.gsub(/[^0-9a-z_]/, "")]
    end
  end

  def generate_username
    Users::UsernameGenerator
      .call(auth_provider_usernames)
  end

  def downcase_email
    self.email = email.downcase if email
  end

  def reject_encoded_word_email
    encoded_word_regex = /=\?[^?]+\?[BbQq]\?[^?]+\?=/

    errors.add(:email, :invalid) if email.match?(encoded_word_regex)
  end

  def bust_cache
    Users::BustCacheWorker.perform_async(id)
  end

  def bust_profile_identity_cache
    Users::BustProfileIdentityCacheWorker.perform_async(id)
  end

  def bust_legacy_username_redirect_cache
    legacy_keys = EdgeCache::LegacySlugRedirectKeys.call(username, exclude_user_id: id)
    return if legacy_keys.empty?

    EdgeCache::PurgeByKeyWorker.perform_async(legacy_keys, [path])
  end

  def bust_profile_details_cache
    Users::BustProfileDetailsCacheWorker.perform_async(id)
  end

  def bust_profile_image_cache
    Users::BustProfileImageCacheWorker.perform_async(id)
  end

  def profile_identity_changed_for_cache?
    saved_change_to_name? || saved_change_to_username?
  end

  def profile_details_changed_for_cache?
    saved_change_to_email? ||
      saved_change_to_twitter_username? ||
      saved_change_to_github_username? ||
      saved_change_to_facebook_username?
  end

  def profile_image_changed_for_cache?
    saved_change_to_profile_image? ||
      (respond_to?(:saved_change_to_profile_image_url?) && saved_change_to_profile_image_url?)
  end

  def enqueue_profile_spam_check
    Users::HandleProfileSpamWorker.perform_async(id)
  end

  def name_contains_spam_trigger_terms?
    return false unless saved_change_to_name?

    Spam::Handler.profile_spam_trigger_term_match?(name)
  end

  def create_conditional_autovomits
    Spam::Handler.handle_user!(user: self)
  end

  def destroy_follows
    follower_relationships = Follow.followable_user(id)
    follower_relationships.destroy_all
    follows.destroy_all
  end

  def can_send_confirmation_email
    return if changes[:email].blank? || id.blank?

    rate_limiter.track_limit_by_action(:send_email_confirmation)
    rate_limiter.check_limit!(:send_email_confirmation)
  rescue RateLimitChecker::LimitReached => e
    errors.add(:email, I18n.t("models.user.could_not_send", e_message: e.message))
  end

  def update_rate_limit
    return unless persisted?

    rate_limiter.track_limit_by_action(:user_update)
    rate_limiter.check_limit!(:user_update)
  rescue RateLimitChecker::LimitReached => e
    errors.add(:base, I18n.t("models.user.user_could_not_be_saved", e_message: e.message))
  end

  def password_matches_confirmation
    return true if password == password_confirmation

    errors.add(:password, I18n.t("models.user.password_not_matched"))
  end

  def create_email_change_note
    return unless unconfirmed_email.present?

    Note.create(
      noteable: self,
      reason: "email_change_requested",
      content: "User requested email change to #{unconfirmed_email}",
    )
  end

  def create_password_change_note
    Note.create(
      noteable: self,
      reason: "password_changed",
      content: "User changed their password",
    )
  end

  # super is Devise's !confirmed?: without it, users confirmed at creation
  # (OAuth signups via skip_confirmation!) still get a confirmation email.
  # Check super first so Devise's after_set_user hook short-circuits in memory
  # for already-confirmed users without reading Settings::SMTP from Redis.
  def confirmation_required?
    super && ForemInstance.smtp_enabled?
  end

  def update_user_roles_cache(role)
    @cached_role_names = nil
    @preloaded_cached_role_names = nil
    authorizer.clear_cache
    Rails.cache.delete("user-#{id}/has_trusted_role")
    Rails.cache.delete("user-#{id}/role_names")
    Rails.cache.delete("user-#{id}/moderator_for_tags")
    Rails.cache.delete("user-#{id}/moderator_for_subforems")
    Rails.cache.delete(Rack::Attack::ADMIN_API_CACHE_KEY) if role.name.in?(Rack::Attack::ADMIN_ROLES)
    if role.name.in?([SubPermissions::ROLE_NAME, "suspended", "spam"])
      Rack::Attack.clear_single_resource_admin_api_cache!
    end
    refresh_auto_audience_segments
    trusted?

    user_class = self.class
    target_user_id = id
    ActiveRecord.after_all_transactions_commit do
      Rails.cache.delete("user-#{target_user_id}/role_names")
      user_class.where(id: target_user_id).touch_all
      Users::BustCacheWorker.perform_async(target_user_id)
    end

    if role.name == "base_subscriber" && role.resource_type.nil?
      ActiveRecord.after_all_transactions_commit do
        Users::RefreshCachedUserOnArticlesWorker.perform_async(target_user_id)
      end
    end

    if role.name.in?(%w[spam suspended limited])
      ActiveRecord.after_all_transactions_commit do
        Page.embed_html.where(user_id: target_user_id).pluck(:slug).each do |page_slug|
          Pages::BustCacheWorker.perform_async(page_slug, nil, target_user_id)
        end
      end
    end

    # Check for spam patterns when user gets spam or suspended role
    return unless role.name.in?(%w[spam suspended])

    ActiveRecord.after_all_transactions_commit do
      Organization.joins(:active_memberships)
        .where(organization_memberships: { user_id: target_user_id })
        .distinct
        .find_each do |org|
          Organizations::BustCacheWorker.perform_async(org.id, org.slug)
          org.pages.embed_html.pluck(:slug).each do |page_slug|
            Pages::BustCacheWorker.perform_async(page_slug, org.id)
          end
        end
    end

    # The domain scan can hit the statement timeout, so keep it out of this
    # callback: an error here rolls back the role grant (and aborts a banish).
    skip_domain_detector = skip_domain_detector_on_spam_role
    calculate_score
    # Article scores include a spam penalty that also governs Algolia indexability,
    # so rescore on every grant/removal regardless of which code path changed the role.
    # ScoreCalcWorker's :until_executing lock coalesces duplicate enqueues.
    ActiveRecord.after_all_transactions_commit do
      Spam::DomainDetectorWorker.perform_async(target_user_id) unless skip_domain_detector
      Article.where(user_id: target_user_id, published: true).find_each(&:async_score_calc)
    end
  end

  def sync_embed_page_slugs
    pages.embed_html.find_each do |embed_page|
      suffix = embed_page.slug.to_s.split("/").last
      next if suffix.blank?

      new_slug = "#{username}/embed/#{suffix}"
      next if embed_page.slug == new_slug
      next if Page.where(slug: new_slug).where.not(id: embed_page.id).exists?

      embed_page.user = self
      embed_page.update!(slug: new_slug)
    end
  end

  def revoke_auth_tokens_on_password_change
    Authentication::AuthToken.revoke_for_user!(id)
  end

  def reset_event_speakers
    self.class.where(id: id).lock.pick(:id)
    event_speakers.update_all(
      user_id: nil,
      status: EventSpeaker.statuses[:unclaimed],
      match_confidence: nil,
      updated_at: Time.current,
    )
  end

  def invalidate_admin_stats_day_on_registration
    Admin::StatsData.invalidate_day(created_at)
  end
end
