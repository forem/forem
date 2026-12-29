class Comment < ApplicationRecord
  include LiquidEmbeddable
  include WebpageTrackable
  has_ancestry
  resourcify

  include PgSearch::Model
  include Reactable
  include AlgoliaSearchable
  include ActivityTrackable
  include ProcessedHtmlFinalizable
  include AiDisclosable

  BODY_MARKDOWN_SIZE_RANGE = (1..25_000)

  COMMENTABLE_TYPES = %w[Article PodcastEpisode].freeze

  LOW_QUALITY_THRESHOLD = -75
  HIDE_THRESHOLD = -400 # hide comments below this threshold

  VALID_SORT_OPTIONS = %w[top latest oldest].freeze

  def ai_disclosure_label
    case ai_disclosure_level
    when "some_ai"
      I18n.t("models.comment.ai_disclosure.some_ai")
    when "fully_autonomous"
      I18n.t("models.comment.ai_disclosure.fully_autonomous")
    when "no_ai"
      I18n.t("models.comment.ai_disclosure.no_ai")
    else
      I18n.t("models.comment.ai_disclosure.not_disclosed")
    end
  end

  URI_REGEXP = %r{
    \A
    (?:https?://)?  # optional scheme
    .+?             # host
    (?::\d+)?       # optional port
    \z
  }x

  # The date that we began limiting the number of user mentions in a comment.
  MAX_USER_MENTION_LIVE_AT = Time.utc(2021, 3, 12).freeze

  belongs_to :commentable, polymorphic: true, optional: true
  belongs_to :user

  counter_culture :commentable,
                  column_name: proc { |comment| comment.deleted? ? nil : :comments_count }

  counter_culture :user

  belongs_to :favorited_by_user, class_name: "User", optional: true

  has_many :mentions, as: :mentionable, inverse_of: :mentionable, dependent: :delete_all
  has_many :notifications, as: :notifiable, inverse_of: :notifiable, dependent: :delete_all
  has_many :ai_audits, as: :affected_content, dependent: :nullify
  has_many :notification_subscriptions, as: :notifiable, inverse_of: :notifiable, dependent: :destroy

  has_many :concept_memberships, as: :record, dependent: :destroy
  has_many :concepts, through: :concept_memberships

  begin
    has_neighbors :semantic_embedding if column_names.include?("semantic_embedding")
  rescue StandardError
    # DB not available yet
  end

  before_validation :evaluate_markdown, if: -> { body_markdown }
  before_save :set_markdown_character_count, if: :body_markdown
  before_save :synchronous_spam_score_check
  before_save :reserve_hourly_mention_capacity
  before_create :adjust_comment_parent_based_on_depth
  after_create :after_create_checks
  after_create :notify_slack_channel_about_warned_users
  after_update :update_descendant_notifications, if: :deleted
  after_update :remove_notifications, if: :remove_notifications?
  before_destroy :before_destroy_actions
  after_destroy :after_destroy_actions

  after_save :commit_hourly_mention_reservation
  after_save :create_conditional_autovomits
  after_save :synchronous_bust
  after_save :bust_cache
  # Run after commit so touching the root comment never acquires a comments row lock
  # while holding the commenter's users row lock (which deadlocks with Reaction#save).
  after_commit :expire_root_fragment, on: %i[create update]
  after_rollback :release_hourly_mention_reservation

  validate :discussion_not_locked, if: :commentable, on: :create
  validate :parent_not_deleted, if: :parent_id, on: :create
  validate :published_article, if: :commentable
  validate :user_mentions_in_markdown
  validate :body_has_content
  validates :body_markdown, presence: true, length: { in: BODY_MARKDOWN_SIZE_RANGE }
  validates :body_markdown, uniqueness: { scope: %i[user_id ancestry commentable_id commentable_type] }
  validates :commentable_id, presence: true, if: :commentable_type
  validates :commentable_type, inclusion: { in: COMMENTABLE_TYPES }, if: :commentable_id
  validates :positive_reactions_count, presence: true
  validates :public_reactions_count, presence: true, numericality: { greater_than_or_equal_to: 0 }
  validates :reactions_count, presence: true
  validates :commentable, on: :create, presence: {
    message: lambda do |object, _data|
      I18n.t("models.comment.has_been_deleted",
             type: I18n.t("models.comment.type.#{object.commentable_type.presence || 'item'}"))
    end
  }

  after_create_commit :record_field_test_event
  after_create_commit :complete_onboarding_welcome_item
  after_create_commit :send_email_notification, if: :should_send_email_notification?
  after_create_commit :enqueue_update_user_interest_embedding, if: :commentable_is_article?

  after_commit :calculate_score, on: %i[create update]
  after_commit :enqueue_article_activity_update, on: :destroy, if: :commentable_is_article?
  after_commit :enqueue_article_dependent_embeds_update,
               on: %i[create update destroy],
               if: :should_update_article_dependent_embeds?

  after_update_commit :update_notifications, if: proc { |comment| comment.saved_changes.include? "body_markdown" }

  pg_search_scope :search_comments,
                  against: %i[body_markdown],
                  using: {
                    tsearch: {
                      prefix: true,
                      highlight: {
                        StartSel: "<mark>",
                        StopSel: "</mark>",
                        MaxFragments: 2
                      }
                    }
                  }

  scope :eager_load_serialized_data, -> { includes(:user, :commentable) }
  scope :favorited, -> { where.not(favorited_by_user_id: nil) }

  def favorited?
    favorited_by_user_id.present?
  end

  scope :good_quality, -> { where("comments.score > ?", LOW_QUALITY_THRESHOLD) }

  alias touch_by_reaction save

  def self.title_deleted
    I18n.t("models.comment.deleted")
  end

  def self.title_hidden
    I18n.t("models.comment.hidden")
  end

  def self.title_image_only
    I18n.t("models.comment.image_only")
  end

  def self.build_comment(params, &blk)
    includes(user: :profile).new(params, &blk)
  end

  def search_id
    "comment_#{id}"
  end

  def path
    "/#{user.username}/comment/#{id_code_generated}"
  rescue StandardError
    "/404.html"
  end

  def parent_or_root_article
    parent || commentable
  end

  def parent_user
    parent_or_root_article.user
  end

  def parent_type
    parent_or_root_article.class.name.downcase
      .gsub("article", "post")
      .gsub("podcastepisode", "episode")
  end

  def id_code_generated
    # 26 is the conversion base
    # eg. 1000.to_s(26) would be "1cc"
    id.to_s(26)
  end

  def custom_css
    MarkdownProcessor::Parser.new(body_markdown).tags_used.map do |tag|
      Rails.application.assets["ltags/#{tag}.css"].to_s
    end.join
  end

  def title(length = 80)
    return self.class.title_deleted if deleted
    return self.class.title_hidden if hidden_by_commentable_user

    # Single-pass Rust kernel; nil (blank text, references cut by the truncation, ...) defers to
    # the Loofah + Nokogiri pipeline below.
    ForemNative.comment_title(processed_html, length) || legacy_title(length)
  end

  def video
    nil
  end

  def readable_publish_date
    if created_at.year == Time.current.year
      I18n.l(created_at, format: :short)
    else
      I18n.l(created_at, format: :short_with_yy)
    end
  end

  def remove_notifications
    Notification.remove_all_without_delay(notifiable_ids: id, notifiable_type: "Comment")
  end

  def safe_processed_html
    processed_html_final.html_safe # rubocop:disable Rails/OutputSafety
  end

  def root_exists?
    ancestry && Comment.exists?(id: ancestry)
  end

  def descendants(depth_options = {})
    scope = super
    return scope unless commentable_id && commentable_type

    scope.where(commentable_id: commentable_id, commentable_type: commentable_type)
  end

  def subtree(depth_options = {})
    scope = super
    return scope unless commentable_id && commentable_type

    scope.where(commentable_id: commentable_id, commentable_type: commentable_type)
  end

  def by_staff_account?
    user == User.staff_account
  end

  def privileged_reaction_counts
    @privileged_reaction_counts ||= reactions.privileged_category.group(:category).count
  end

  def calculate_score
    Comments::CalculateScoreWorker.perform_async(id)
  end
  alias async_score_calc calculate_score

  def subforem_id
    commentable&.subforem_id
  end

  # === ActivityTrackable (Customer.io CDP activity events) ===
  # comment_created / _updated / _deleted. No draft state, so create publishes.

  # The body is deliberately absent; the CDP consumer keys off the ids.
  def trackable_activity_payload
    {
      "commentable_type" => commentable_type,
      "commentable_id" => commentable_id,
      "commentable_user_id" => commentable.try(:user_id),
      "parent_id" => parent_id,
      "path" => path
    }
  end

  # CommentsController#destroy soft deletes a comment with replies and hard
  # destroys one without, so removal is caught on both paths.
  def trackable_activity_event(phase)
    case phase
    when :created then "comment_created"
    when :updated then trackable_update_event
    when :destroyed then "comment_deleted"
    end
  end

  # Only a body edit counts; rows churn on scores, counters and embeddings.
  def trackable_update_event
    changed_keys = trackable_changed_keys
    return (deleted? ? "comment_deleted" : nil) if changed_keys.include?("deleted")

    "comment_updated" if changed_keys.include?("body_markdown")
  end
  private :trackable_activity_payload, :trackable_activity_event, :trackable_update_event

  private

  def commentable_is_article?
    commentable_type == "Article"
  end

  def should_update_article_dependent_embeds?
    return false unless commentable_is_article? && commentable_id.present?

    if destroyed? || previously_new_record?
      !deleted?
    else
      saved_change_to_deleted?
    end
  end

  def enqueue_article_dependent_embeds_update
    Articles::UpdateDependentEmbedsWorker.schedule_for_engagement(commentable_id)
  end

  def enqueue_update_user_interest_embedding
    UpdateUserInterestEmbeddingWorker.perform_async(user_id, commentable_id, 0.3)
  end

  def enqueue_article_activity_update
    # Score-driven create/destroy enqueues are emitted from
    # Comments::CalculateScore (which uses update_columns and therefore
    # bypasses callbacks). This after_commit only handles the destroy case:
    # if a counted (score > 0) comment is removed, decrement the cache.
    return unless destroyed?
    return unless score.to_i.positive?

    payload = { "iso" => created_at.to_date.iso8601 }
    Articles::UpdateArticleActivityWorker.perform_async(commentable_id, "comment", "destroy", payload)
  end

  def remove_notifications?
    deleted? || hidden_by_commentable_user?
  end

  def update_notifications
    Notification.update_notifications(self)
  end

  def update_descendant_notifications
    return unless has_children?

    Comment.where(id: descendant_ids).find_each do |comment|
      Notification.update_notifications(comment)
    end
  end

  def send_to_moderator
    return if user && user.comments_count > 2

    Notification.send_moderation_notification(self)
  end

  def evaluate_markdown
    return unless user

    renderer = ContentRenderer.new(body_markdown, source: self, user: user)
    self.processed_html = renderer.process(link_attributes: { rel: "nofollow" }).processed_html
    wrap_timestamps_if_video_present! if commentable
    shorten_urls!
  rescue ContentRenderer::ContentParsingError => e
    errors.add(:base, ErrorMessages::Clean.call(e.message))
  end

  def adjust_comment_parent_based_on_depth
    return unless parent_exists? && (parent.depth > 1 && parent.has_children?)

    last_descendant_id = parent.descendant_ids.last
    self.parent_id = last_descendant_id if last_descendant_id
  end

  def wrap_timestamps_if_video_present!
    return unless commentable_type != "PodcastEpisode" && commentable.video.present?

    self.processed_html = processed_html.gsub(/(([0-9]:)?)(([0-5][0-9]|[0-9])?):[0-5][0-9]/) do |string|
      "<a href='#{commentable.path}?t=#{string}'>#{string}</a>"
    end
  end

  def shorten_urls!
    shortened = ForemNative.shorten_comment_urls(processed_html) || legacy_shorten_urls
    self.processed_html = shortened.html_safe # rubocop:disable Rails/OutputSafety
  end

  def legacy_shorten_urls
    doc = Nokogiri::HTML.fragment(processed_html)
    doc.css("a").each do |anchor|
      next if anchor.inner_html.include?("<img")

      urls = anchor.content.scan(URI_REGEXP).flatten
      anchor_content = anchor.content
      urls.each do |url|
        anchor_content.sub!(/#{Regexp.escape(url)}/, strip_url(url))
      end
      anchor.inner_html = anchor.inner_html.sub(/#{Regexp.escape(anchor.content)}/, anchor_content)
    end
    doc.to_html
  end

  def after_create_checks
    create_id_code
  end

  def create_id_code
    update_column(:id_code, id.to_s(26))
  end

  def expire_root_fragment
    if root_exists?
      root_record = root
      root_record.touch if root_record&.persisted? && !root_record.destroyed?
    elsif persisted? && !destroyed? && !saved_changes?
      touch
    end
  end

  def after_destroy_actions
    recalculate_article_displayed_comments_count_on_destroy
    Users::BustCacheWorker.perform_async(user_id)
    user.touch(:last_comment_at) if user&.persisted?
  end

  def before_destroy_actions
    if commentable&.persisted? && commentable.respond_to?(:last_comment_at)
      commentable.touch(:last_comment_at)
    end
    ancestors.update_all(updated_at: Time.current)
    Comments::BustCacheWorker.new.perform(id)
  end

  def bust_cache
    Comments::BustCacheWorker.perform_async(id)
  end

  def synchronous_bust
    if commentable&.persisted? && !commentable.destroyed?
      commentable.reload
      recalculate_article_displayed_comments_count
      commentable.touch(:last_comment_at) if commentable.respond_to?(:last_comment_at)
      defer_commentable_purge(commentable)
    end
    user.touch(:last_comment_at) if user&.persisted?
  end

  def recalculate_article_displayed_comments_count
    return unless commentable.is_a?(Article)
    return unless saved_change_to_deleted? || (saved_change_to_id? && !author_is_spam?)

    Comments::Count.call(commentable, recalculate: true)
  end

  def author_is_spam?
    return false unless user&.cached_role_names&.include?("spam")

    user.spam?
  end

  def recalculate_article_displayed_comments_count_on_destroy
    return if destroyed_by_commentable_association?
    return unless commentable.is_a?(Article) && commentable.persisted? && !commentable.destroyed?

    commentable.reload
    previous_count = commentable.displayed_comments_count
    new_count = Comments::Count.call(commentable, recalculate: true)
    defer_commentable_purge(commentable) if previous_count != new_count
  end

  def defer_commentable_purge(target)
    ActiveRecord.after_all_transactions_commit { target.purge }
  end

  def destroyed_by_commentable_association?
    destroyed_by_association&.options&.dig(:as) == :commentable
  end

  def create_conditional_autovomits
    # return if nothing has changed in body markdown
    return unless saved_change_to_body_markdown? || created_at > 1.minute.ago

    Comments::HandleSpamWorker.perform_async(id)
  end

  def send_email_notification
    Comments::SendEmailNotificationWorker.perform_in(120.seconds, id)
  end

  def synchronous_spam_score_check
    self.score = -3 if user.registered_at > 48.hours.ago && body_markdown.include?("http")
    self.score = -5 if Settings::RateLimit.trigger_spam_for?(text: [title, body_markdown].join("\n"))
  end

  def should_send_email_notification?
    parent_exists? &&
      parent_user.class.name != "Podcast" &&
      parent_user != user &&
      parent_user.notification_setting.email_comment_notifications &&
      parent_user.email &&
      user&.badge_achievements_count&.positive? &&
      parent_or_root_article.receive_notifications
  end

  def strip_url(url)
    url.sub!(%r{https://}, "") if url.include?("https://")
    url.sub!(%r{http://}, "")  if url.include?("http://")
    url.sub!(/www./, "")       if url.include?("www.")
    url = url.truncate(37) unless url.include?(" ")
    url
  end

  def set_markdown_character_count
    # body_markdown is actually markdown, but that's a separate issue to be fixed soon
    self.markdown_character_count = body_markdown.size
  end

  def discussion_not_locked
    return unless commentable_type == "Article" && commentable.discussion_lock

    errors.add(:commentable_id, I18n.t("models.comment.locked"))
  end

  def parent_not_deleted
    return unless Comment.exists?(id: parent_id, deleted: true)

    errors.add(:base, I18n.t("models.comment.parent_deleted"))
  end

  def published_article
    return unless commentable_type == "Article" && !commentable.published

    errors.add(:commentable_id, I18n.t("models.comment.published_article"))
  end

  # Validates per-comment and hourly @-mention rate limits based on the commenter's trust tier.
  def user_mentions_in_markdown
    return if created_at.present? && created_at.before?(MAX_USER_MENTION_LIVE_AT)

    mentions_count = mentioned_user_link_count
    if mentions_count > Settings::RateLimit.mention_creation
      errors.add(:base,
                 I18n.t("models.comment.mention_too_many",
                        count: Settings::RateLimit.mention_creation))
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
      errors.add(:base, I18n.t("models.comment.mention_too_many", count: max_for_user))
      return
    end

    return unless user.rate_limiter.mention_rate_limit_reached?(
      new_mentions_count: other_mentioned_usernames.size,
      exclude_notifiable: self,
    )

    errors.add(:base, I18n.t("models.comment.mention_rate_limit_reached"))
  end

  # Atomically reserves hourly mention capacity under a user lock before saving.
  def reserve_hourly_mention_capacity
    @hourly_mention_reservation = nil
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
      errors.add(:base, I18n.t("models.comment.mention_rate_limit_reached"))
      throw(:abort)
    end

    @hourly_mention_reservation = reservation
  end

  # Records the comment's persisted ID against the hourly mention cache after save.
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

  def body_has_content
    return if body_markdown.blank?
    return if processed_html.blank?

    native = ForemNative.comment_html_has_content(processed_html)
    return if native == true
    return if native.nil? && legacy_body_has_content?

    errors.add(:body_markdown, I18n.t("models.comment.cannot_be_empty"))
  end

  def legacy_body_has_content?
    # Allow comments with media content (images, videos, iframes, etc.)
    # Note: hr (horizontal rule) is not included as it's not meaningful content
    media_tags = %w[img iframe video audio object embed script]

    return true if processed_html.match?(/<(#{media_tags.join('|')})(>|\s)/i)

    # Strip HTML tags and unescape HTML entities to check for actual text content
    text_content = ActionController::Base.helpers.strip_tags(processed_html)
    text_content = CGI.unescapeHTML(text_content).strip

    text_content.present?
  end

  def record_field_test_event
    return if FieldTest.config["experiments"].nil?

    Users::RecordFieldTestEventWorker
      .perform_async(user_id, AbExperiment::GoalConversionHandler::USER_CREATES_COMMENT_GOAL)
  end

  def complete_onboarding_welcome_item
    return unless commentable_type == "Article"

    welcome = Article.cached_admin_published_with("welcome")
    return unless welcome && commentable_id == welcome.id

    user.onboarding_checklist&.complete_item!("comment_in_welcome")
  end

  def notify_slack_channel_about_warned_users
    Slack::Messengers::CommentUserWarned.call(comment: self)
  end

  def parent_exists?
    parent_id && Comment.exists?(id: parent_id)
  end

  def legacy_title(length)
    text = ActionController::Base.helpers.strip_tags(processed_html).strip
    return self.class.title_image_only if only_contains_image?(text)

    truncated_text = ActionController::Base.helpers.truncate(text, length: length).gsub("&#39;", "'").gsub("&amp;", "&")
    Nokogiri::HTML.fragment(truncated_text).text # unescapes all HTML entities
  end

  # Matches any numeric character reference other than `&#39;` (the apostrophe escape emitted in
  # inline code spans), since a numeric entity could spell `mentioned-user` inside a class attribute.
  NON_APOSTROPHE_NUMERIC_ENTITY_REGEX = /&#(?!39;)/
  private_constant :NON_APOSTROPHE_NUMERIC_ENTITY_REGEX

  # Counts `.mentioned-user` links (added by Html::Parser#user_link_if_exists) via the
  # single-pass ForemNative kernel, falling back to Nokogiri on entity-encoded classes or
  # malformed HTML.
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

  def only_contains_image?(stripped_text)
    # If stripped text is blank and processed html has <img> tags, then it's an image-only comment
    stripped_text.blank? && processed_html.include?("<img")
  end
end
