class Organization < ApplicationRecord
  resourcify
  include CloudinaryHelper
  include PgSearch::Model
  include AlgoliaSearchable

  include Images::Profile.for(:profile_image_url)

  extend UniqueAcrossModels
  COLOR_HEX_REGEXP = /\A#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{3})\z/
  INTEGER_REGEXP = /\A\d+\z/

  SOCIAL_LINK_PLATFORMS = %w[youtube discord linkedin instagram facebook spotify twitch mastodon].freeze
  SOCIAL_LINK_DOMAINS = {
    "youtube" => /(youtube\.com|youtu\.be)\z/i,
    "discord" => /(discord\.com|discord\.gg)\z/i,
    "linkedin" => /linkedin\.com\z/i,
    "instagram" => /instagram\.com\z/i,
    "facebook" => /(facebook\.com|fb\.com)\z/i,
    "spotify" => /(spotify\.com|open\.spotify\.com)\z/i,
    "twitch" => /twitch\.tv\z/i,
    "mastodon" => nil
  }.freeze
  VERIFICATION_STATUS_PENDING = "pending".freeze
  VERIFICATION_STATUS_SUCCESS = "success".freeze
  VERIFICATION_STATUS_FAILED = "failed".freeze
  VERIFICATION_STATUS_ADMIN = "admin_verified".freeze

  enum :tls_status, { not_started: 0, pending: 1, issued: 2, failed: 3 }

  acts_as_followable

  # Set by the organization settings form, where Pro organizations' own admins pick fewer related
  # tags than site admins may set.
  attr_accessor :related_tag_names_limit

  before_validation :normalize_directory_categories
  before_validation :normalize_related_tag_names
  before_validation :downcase_slug
  before_validation :normalize_custom_domain
  before_validation :check_for_slug_change
  before_validation :evaluate_markdown

  before_save :remove_at_from_usernames
  before_save :generate_secret
  before_save :reset_verification_on_domain_change
  before_save :set_baseline_score_on_verification_change


  after_save :bust_cache
  after_save :generate_social_images
  after_save :schedule_active_related_tag_names_cache_bust

  after_update_commit :conditionally_update_articles
  after_update_commit :recompile_pages, if: -> { saved_change_to_name? || saved_change_to_slug? || saved_change_to_summary? }
  after_save_commit :manage_fastly_tls_subscription
  after_destroy_commit :bust_cache
  after_destroy_commit -> { self.class.bust_active_related_tag_names_cache }

  pg_search_scope :search_organizations, against: :name

  has_many :articles, dependent: :nullify
  has_many :article_notices, as: :owner, dependent: :destroy
  has_many :collections, dependent: :nullify
  has_many :credits, dependent: :restrict_with_error
  has_many :billboards, class_name: "Billboard", dependent: :destroy
  has_many :events, dependent: :nullify
  has_many :listings, dependent: :destroy
  has_many :notifications, dependent: :delete_all
  has_many :lead_forms, class_name: "OrganizationLeadForm", dependent: :destroy
  has_many :pages, dependent: :nullify
  has_many :article_references, class_name: "ArticleOrganizationReference", inverse_of: :organization,
                                dependent: :delete_all
  has_many :organization_memberships, dependent: :delete_all
  has_many :profile_pins, as: :profile, inverse_of: :profile, dependent: :destroy
  has_many :unspent_credits, -> { where spent: false }, class_name: "Credit", inverse_of: :organization
  has_many :users, through: :organization_memberships
  has_many :active_memberships, -> { where.not(type_of_user: "pending") }, class_name: "OrganizationMembership"
  has_many :active_users, through: :active_memberships, source: :user

  RELATED_TAG_NAMES_MAX = 10
  PRO_RELATED_TAG_NAMES_MAX = 3
  RELATED_TAG_INPUT_MAX_BYTES = 2.kilobytes
  PREFERRED_TAG_MAX_HOPS = 5
  RELATED_TAG_NAME_REGEXP = /\A[[:alnum:]]{1,30}\z/
  ACTIVE_RELATED_TAG_NAMES_GEN_KEY = "organization_active_related_tag_names/generation".freeze

  DIRECTORY_CATEGORIES = %w[ai_agents cloud_infrastructure data_databases web_frontend devops_platform backend_languages apis_integration security testing_quality mobile open_source education_community developer_tools publication].freeze

  validates :directory_intro, length: { maximum: 160 }
  validates :directory_categories, length: { maximum: 3 }
  validate :directory_categories_are_supported
  validate :related_tag_names_are_valid
  validates :articles_count, presence: true
  validates :bg_color_hex, format: COLOR_HEX_REGEXP, allow_blank: true
  validates :company_size, format: { with: INTEGER_REGEXP, message: :integer_only, allow_blank: true }
  validates :company_size, length: { maximum: 7 }, allow_nil: true
  validates :credits_count, presence: true
  validates :cta_body_markdown, length: { maximum: 256 }
  validates :cta_button_text, length: { maximum: 20 }
  validates :cta_button_url, length: { maximum: 255 }, url: { allow_blank: true, no_local: true }
  validates :github_username, length: { maximum: 50 }
  validates :location, :email, length: { maximum: 64 }
  validates :name, :profile_image, presence: true
  validates :name, length: { maximum: 50 }
  validates :proof, length: { maximum: 1500 }
  validates :secret, length: { is: 100 }, allow_nil: true
  validates :secret, uniqueness: true
  validates :spent_credits_count, presence: true
  validates :summary, length: { maximum: 250 }
  validates :tag_line, length: { maximum: 60 }
  validates :tech_stack, :story, length: { maximum: 640 }
  validates :text_color_hex, format: COLOR_HEX_REGEXP, allow_blank: true
  validates :twitter_username, length: { maximum: 15 }
  validates :unspent_credits_count, presence: true
  validates :url, length: { maximum: 200 }, url: { allow_blank: true, no_local: true }
  validates :custom_domain, uniqueness: { allow_blank: true }, format: { with: /\A[a-z0-9]+([\-\.]{1}[a-z0-9]+)*\.[a-z]{2,}\z/ix, allow_blank: true }
  validates :verification_url, length: { maximum: 200 }, url: { allow_blank: true, no_local: true }
  validates :baseline_score, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :validate_social_links
  validate :validate_header_cta
  validate :custom_domain_must_not_be_app_domain

  unique_across_models :slug, length: { in: 2..30 }

  mount_uploader :profile_image, ProfileImageUploader
  mount_uploader :cover_image, CoverImageUploader

  alias_attribute :username, :slug
  alias_attribute :old_username, :old_slug
  alias_attribute :old_old_username, :old_old_slug
  alias_attribute :website_url, :url

  def self.parse_related_tag_names(value)
    return unless value.is_a?(String) && value.bytesize <= RELATED_TAG_INPUT_MAX_BYTES
    return [] if value.blank?

    value.tr(",", " ").split.presence || [value]
  end

  def self.preferred_tag_names(names)
    PREFERRED_TAG_MAX_HOPS.times do
      resolved = Tag.find_preferred_aliases_for(names)
      break if resolved == names

      names = resolved
    end
    names
  end

  def self.active_related_tag_names
    return fetch_active_related_tag_names.to_set if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

    RequestStore.fetch(:organization_active_related_tag_names) do
      key = "organization_active_related_tag_names/#{active_related_tag_names_generation}"
      Array(Rails.cache.fetch(key, expires_in: 2.minutes) { fetch_active_related_tag_names }).to_set.freeze
    end
  end

  def self.bust_active_related_tag_names_cache
    RequestStore.store.delete(:organization_active_related_tag_names)
    return if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

    3.times { return if Rails.cache.write(ACTIVE_RELATED_TAG_NAMES_GEN_KEY, SecureRandom.hex(8)) }
    Rails.cache.delete(ACTIVE_RELATED_TAG_NAMES_GEN_KEY)
  end

  def self.active_related_tag_names_generation
    key = ACTIVE_RELATED_TAG_NAMES_GEN_KEY
    Rails.cache.read(key) || begin
      gen = SecureRandom.hex(8)
      Rails.cache.write(key, gen, unless_exist: true) ? gen : (Rails.cache.read(key) || gen)
    end
  end

  def self.fetch_active_related_tag_names
    uncached do
      unscoped.where(related_cards_hidden: false).where("related_tag_names <> '{}'::varchar[]")
        .distinct.pluck(Arel.sql("unnest(related_tag_names)"))
    end
  end
  private_class_method :active_related_tag_names_generation, :fetch_active_related_tag_names

  # Rewrites a tag that just became an alias to its preferred name in every organization's related
  # tags, the way Tags::AliasRetagWorker retags posts. Each row is locked and reread, so a
  # concurrent edit is kept, and saved without validation so an unrelated invalid field can't
  # strand the old name.
  def self.replace_related_tag(name, preferred_name)
    where("related_tag_names && ARRAY[?]::varchar[]", [name]).find_each do |organization|
      organization.with_lock do
        next unless organization.related_tag_names.include?(name)

        names = organization.related_tag_names.map { |tag| tag == name ? preferred_name : tag }
        names = preferred_tag_names(names)
        organization.related_tag_names = names.uniq
        organization.save!(validate: false)
      end
    end
  end

  def self.simple_name_match(query)
    scope = order(:name)
    query&.strip!
    return scope if query.blank?

    scope.where("name ILIKE ?", "%#{query}%")
  end

  def self.integer_only
    I18n.t("models.organization.integer_only")
  end

  def self.reserved_word
    I18n.t("models.organization.reserved_word")
  end

  def self.find_by_slug_or_legacy(slug)
    find_by(slug: slug) || find_by(old_slug: slug) || find_by(old_old_slug: slug)
  end

  def self.same_url_host?(first_url, second_url)
    return false if first_url.blank? || second_url.blank?

    first_host = UrlDomainHelper.extract_host(first_url)
    second_host = UrlDomainHelper.extract_host(second_url)
    first_host.present? && first_host == second_host
  end

  def check_for_slug_change
    return unless slug_changed?

    previous_old = old_slug == slug ? old_old_slug : old_slug
    self.old_old_slug = previous_old == slug ? nil : previous_old
    self.old_slug = slug_was
    Organizations::UpdateOrganizationArticlesPathsWorker.perform_async(id, slug_was, slug)
  end

  def path
    "/#{slug}"
  end

  def generate_secret
    self.secret = generated_random_secret if secret.blank?
  end

  def generated_random_secret
    SecureRandom.hex(50)
  end

  def approved_and_filled_out_cta?
    cta_processed_html?
  end

  def profile_image_90
    profile_image_url_for(length: 90)
  end

  def enough_credits?(num_credits_needed)
    credits.unspent.size >= num_credits_needed
  end

  def destroyable?
    organization_memberships.count == 1 && articles.count.zero? && credits.count.zero?
  end

  def public_articles_count
    articles.published.count
  end

  # NOTE: We use Organization and User objects interchangeably. Since the former
  # don't have profiles we return self instead.
  def profile
    self
  end

  def cached_base_subscriber?
    false
  end

  def cached_community_leader?
    false
  end

  def fully_trusted?
    fully_trusted == true
  end

  def verified?
    verified == true
  end

  def readme_page?
    main_page.present?
  end

  def ordered_pages
    pages.non_embed_html.order(:position, :created_at, :id)
  end

  def ordered_embed_pages
    pages.embed_html.order(:created_at, :id)
  end

  def can_serve_embed_pages?
    return false unless FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[self])

    if active_memberships.exists?
      blocked_user_ids = UserRole.joins(:role).where(roles: { name: %w[spam suspended] }).select(:user_id)
      return false unless active_users.where.not(id: blocked_user_ids).exists?

      if !verified? && !fully_trusted? && baseline_score.zero? && active_users.sum(:score).negative?
        return false
      end
    end

    true
  end

  def main_page
    ordered_pages.first
  end

  def social_link(platform)
    social_links&.dig(platform.to_s)
  end

  def header_cta?
    header_cta.present? && header_cta["text"].present?
  end

  def header_cta_dropdown?
    header_cta? && header_cta["links"].is_a?(Array) && header_cta["links"].any?
  end

  def flipper_id
    "Organization;#{id}"
  end

  private

  def normalize_directory_categories
    self.directory_categories = Array(directory_categories).compact_blank.uniq
  end

  # Posts store a tag's preferred name, so aliases resolve to it before the list is counted.
  def normalize_related_tag_names
    return unless related_tag_names_changed?

    names = Array(related_tag_names).map { |name| name.to_s.strip.delete_prefix("#").downcase }.uniq
    return if names.any?(&:empty?)

    self.related_tag_names = self.class.preferred_tag_names(names).uniq
  end

  def related_tag_names_are_valid
    errors.add(:related_tag_names, :invalid) unless related_tag_names.all?(RELATED_TAG_NAME_REGEXP)
    limit = related_tag_names_limit || RELATED_TAG_NAMES_MAX
    return if related_tag_names.size <= limit || (related_tag_names_limit && !related_tag_names_changed?)

    errors.add(:related_tag_names, I18n.t("models.organization.related_tag_names_too_many", count: limit))
  end

  def directory_categories_are_supported
    errors.add(:directory_categories, :inclusion) unless (directory_categories - DIRECTORY_CATEGORIES).empty?
  end

  HEADER_CTA_MAX_TEXT = 40
  HEADER_CTA_MAX_URL = 200
  HEADER_CTA_MAX_LINKS = 12
  SOCIAL_IMAGE_TRIGGER_ATTRIBUTES = %i[
    name slug profile_image bg_color_hex summary tag_line location url
  ].freeze

  def validate_header_cta
    return if header_cta.blank?

    text = header_cta["text"]
    url = header_cta["url"]
    links = header_cta["links"]

    if text.present? && text.length > HEADER_CTA_MAX_TEXT
      errors.add(:header_cta, I18n.t("models.organization.header_cta_text_too_long", max: HEADER_CTA_MAX_TEXT))
      return
    end

    if url.present?
      if url.length > HEADER_CTA_MAX_URL
        errors.add(:header_cta, I18n.t("models.organization.header_cta_url_too_long", max: HEADER_CTA_MAX_URL))
        return
      end

      unless url.match?(/\A#{URI::DEFAULT_PARSER.make_regexp(%w[http https mailto])}\z/)
        errors.add(:header_cta, I18n.t("models.organization.header_cta_url_invalid", default: "Link must be a valid HTTP, HTTPS, or Mailto URL"))
        return
      end
    end

    validate_header_cta_links(links) if links.present?
  end

  def validate_header_cta_links(links)
    unless links.is_a?(Array)
      errors.add(:header_cta, I18n.t("models.organization.header_cta_links_invalid"))
      return
    end

    if links.length > HEADER_CTA_MAX_LINKS
      errors.add(:header_cta, I18n.t("models.organization.header_cta_too_many_links", max: HEADER_CTA_MAX_LINKS))
      return
    end

    links.each do |link|
      unless link.is_a?(Hash) && link["text"].present? && link["url"].present?
        errors.add(:header_cta, I18n.t("models.organization.header_cta_link_missing_fields"))
        return
      end

      if link["text"].length > HEADER_CTA_MAX_TEXT
        errors.add(:header_cta, I18n.t("models.organization.header_cta_text_too_long", max: HEADER_CTA_MAX_TEXT))
        return
      end

      if link["url"].length > HEADER_CTA_MAX_URL
        errors.add(:header_cta, I18n.t("models.organization.header_cta_url_too_long", max: HEADER_CTA_MAX_URL))
        return
      end

      unless link["url"].match?(/\A#{URI::DEFAULT_PARSER.make_regexp(%w[http https mailto])}\z/)
        errors.add(:header_cta, I18n.t("models.organization.header_cta_url_invalid", default: "Link must be a valid HTTP, HTTPS, or Mailto URL"))
        return
      end
    end
  end

  def validate_social_links
    return if social_links.blank?

    social_links.each do |platform, url|
      next if url.blank?

      unless SOCIAL_LINK_PLATFORMS.include?(platform)
        errors.add(:social_links, I18n.t("models.organization.unknown_platform", platform: platform))
        next
      end

      if url.length > 200
        errors.add(:social_links, I18n.t("models.organization.social_link_too_long", platform: platform))
      end

      unless url.match?(/\A#{URI::DEFAULT_PARSER.make_regexp(%w[http https])}\z/)
        errors.add(:social_links, I18n.t("models.organization.social_link_invalid", default: "must be valid HTTP or HTTPS URLs"))
        next
      end

      domain_regex = SOCIAL_LINK_DOMAINS[platform]
      if domain_regex
        host = begin
                 URI.parse(url).host
               rescue URI::InvalidURIError
                 nil
               end

        unless host && host.match?(domain_regex)
          errors.add(:social_links, I18n.t("models.organization.social_link_domain_mismatch", platform: platform.capitalize, default: "URL domain must match the selected platform (#{platform.capitalize})"))
        end
      end
    end
  end

  def generate_social_images
    return if previously_new_record?
    return unless SOCIAL_IMAGE_TRIGGER_ATTRIBUTES.any? { |attr| saved_change_to_attribute?(attr) }

    ActiveRecord.after_all_transactions_commit { Images::SocialImageWorker.perform_async(id, self.class.name) }
  end

  def evaluate_markdown
    self.cta_processed_html = MarkdownProcessor::Parser.new(cta_body_markdown).evaluate_limited_markdown
  end

  def reset_verification_on_domain_change
    return unless persisted? && url_changed? && verified? && verified_was
    return if url.blank? && url_was.blank?
    return if self.class.same_url_host?(url_was, url)

    clear_verification_fields
  end

  def clear_verification_fields
    self.verified = false
    self.verified_at = nil
    self.verification_status = nil
    self.verification_error = nil
    self.verification_url = nil
  end

  def set_baseline_score_on_verification_change
    return unless will_save_change_to_verified?

    if verified?
      self.baseline_score = Settings::UserExperience.index_minimum_score.to_i
    else
      self.baseline_score = 0
    end
  end

  def remove_at_from_usernames
    self.twitter_username = twitter_username.delete("@") if twitter_username
    self.github_username = github_username.delete("@") if github_username
  end

  def downcase_slug
    self.slug = slug&.downcase
  end

  def normalize_custom_domain
    self.custom_domain = custom_domain.to_s.strip.presence&.downcase
  end

  def custom_domain_must_not_be_app_domain
    return if custom_domain.blank?
    
    app_domain = Settings::General.app_domain
    if custom_domain == app_domain || custom_domain.ends_with?(".#{app_domain}")
      errors.add(:custom_domain, "cannot be the main application domain or a subdomain of it")
    end
  end

  def manage_fastly_tls_subscription
    return unless saved_change_to_custom_domain?

    old_domain, new_domain = saved_change_to_custom_domain
    fastly_api_key_present = ApplicationConfig["FASTLY_API_KEY"].present?

    if old_domain.present? && tls_subscription_id.present?
      previous_tls_subscription_id = tls_subscription_id
      update_columns(tls_subscription_id: nil, tls_status: Organization.tls_statuses[:not_started])
      
      if fastly_api_key_present
        Organizations::DeleteCustomDomainWorker.perform_async(previous_tls_subscription_id)
      end
    end

    if new_domain.present? && fastly_api_key_present && tls_subscription_id.blank? && tls_status == "not_started"
      Organizations::ProvisionCustomDomainWorker.perform_async(id)
    end
  end

  def conditionally_update_articles
    return unless Article::ATTRIBUTES_CACHED_FOR_RELATED_ENTITY.detect { |attr| saved_change_to_attribute?(attr) }

    article_ids = articles.ids.map { |id| [id] }
    Organizations::SaveArticleWorker.perform_bulk(article_ids)
  end

  # The edge purge waits for the commit, so a request served between the purge and the commit
  # can't cache the old row again (a hidden organization's related card, say).
  def bust_cache
    organization_id = id
    organization_slug = slug
    ActiveRecord.after_all_transactions_commit do
      Organizations::BustCacheWorker.perform_async(organization_id, organization_slug)
    end
    MemoryFirstCache.delete("org_custom_domain:#{id}")
  end

  def recompile_pages
    return unless FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[self])

    Organizations::RecompilePagesWorker.perform_async(id)
  end

  def schedule_active_related_tag_names_cache_bust
    return if previously_new_record? && (related_cards_hidden? || related_tag_names.blank?)
    return unless previously_new_record? || saved_change_to_related_tag_names? || saved_change_to_related_cards_hidden?

    ActiveRecord.after_all_transactions_commit { self.class.bust_active_related_tag_names_cache }
  end
end
