class ArticleNotice < ApplicationRecord
  ALLOWED_PLACEMENTS = %w[body discussion].freeze
  ALLOWED_OWNER_TYPES = %w[Organization User].freeze
  MAX_BODY_MARKDOWN_LENGTH = 300
  ALLOWED_LINK_SCHEMES = %w[http https mailto].freeze
  FORBIDDEN_HTML_TAGS = %w[
    applet audio base button canvas embed figcaption figure form frame frameset
    iframe img input link math meta noscript object param picture script select
    source style svg template textarea track video
  ].freeze
  FORBIDDEN_HTML_SELECTOR = FORBIDDEN_HTML_TAGS.join(",").freeze
  LIQUID_TAG_REGEX = /\{%[\s\S]*?%\}|\{\{[\s\S]*?\}\}/
  OWNER_ORDER_SQL = Arel.sql(
    "CASE WHEN article_notices.owner_type IS NULL THEN 0 " \
    "WHEN article_notices.owner_type = 'Organization' THEN 1 " \
    "ELSE 2 END ASC, article_notices.created_at ASC, article_notices.id ASC",
  )

  belongs_to :article, counter_cache: true, inverse_of: :article_notices
  belongs_to :owner, polymorphic: true, optional: true

  scope :site_owned, -> { where(owner_type: nil, owner_id: nil) }
  scope :organization_owned, -> { where(owner_type: "Organization") }
  scope :user_owned, -> { where(owner_type: "User") }
  scope :for_placement, ->(placement) { where(placement: placement) }
  scope :display_order, -> { order(OWNER_ORDER_SQL) }

  before_validation :normalize_body_markdown
  before_validation :evaluate_markdown

  validates :body_markdown, presence: true, length: { maximum: MAX_BODY_MARKDOWN_LENGTH }
  validates :placement, inclusion: { in: ALLOWED_PLACEMENTS }
  validate :validate_owner_consistency
  validate :validate_body_markdown_restrictions, if: -> { body_markdown.present? }

  after_commit :purge_article

  def site_owned?
    owner_type.nil? && owner_id.nil?
  end

  def organization_owned?
    owner_type == "Organization"
  end

  def user_owned?
    owner_type == "User"
  end

  def owner_kind
    return "site" if site_owned?

    owner_type.downcase
  end

  def attribution_name(default_site_name: Settings::Community.community_name)
    return default_site_name if site_owned?

    owner&.name.presence || default_site_name
  end

  private

  def normalize_body_markdown
    self.owner_type = owner_type.presence
    self.body_markdown = body_markdown.gsub(/\r\n?/, "\n") if body_markdown.is_a?(String)
  end

  def evaluate_markdown
    @markdown_xss_attempt = false
    @rendered_raw_html = nil

    if body_markdown.blank?
      self.processed_html = ""
      return
    end

    parser = MarkdownProcessor::Parser.new(body_markdown)
    parser.catch_xss_attempts(body_markdown)
    @rendered_raw_html = parser.render_plain_markdown
    self.processed_html = parser.evaluate_article_notice_markdown(rendered: @rendered_raw_html)
    self.processed_html = mark_links_as_user_generated(processed_html) unless site_owned?
  rescue ArgumentError
    @markdown_xss_attempt = true
    self.processed_html = ""
  end

  def mark_links_as_user_generated(html)
    fragment = Nokogiri::HTML5.fragment(html)
    fragment.css("a").each { |link| link["rel"] = (link["rel"].to_s.split | %w[nofollow ugc]).join(" ") }
    fragment.to_html
  end

  def validate_owner_consistency
    return if site_owned?

    if owner_type.blank? || owner_id.blank?
      errors.add(:owner, I18n.t("models.article_notice.invalid_owner"))
      return
    end

    unless ALLOWED_OWNER_TYPES.include?(owner_type)
      errors.add(:owner_type, I18n.t("models.article_notice.unsupported_owner_type"))
      return
    end

    errors.add(:owner, I18n.t("models.article_notice.owner_not_found")) if owner.nil?
  end

  def validate_body_markdown_restrictions
    if @markdown_xss_attempt
      errors.add(:body_markdown, I18n.t("models.article_notice.invalid_markdown"))
      return
    end

    if body_markdown.match?(LIQUID_TAG_REGEX)
      errors.add(:body_markdown, I18n.t("models.article_notice.no_images_or_embeds"))
      return
    end

    raw_doc = Nokogiri::HTML5.fragment(@rendered_raw_html.to_s)
    if raw_doc.css(FORBIDDEN_HTML_SELECTOR).any?
      errors.add(:body_markdown, I18n.t("models.article_notice.no_images_or_embeds"))
    end

    if raw_doc.css("a").any? { |link| !safe_link_href?(link["href"]) }
      errors.add(:body_markdown, I18n.t("models.article_notice.invalid_link_url"))
    end

    return if errors[:body_markdown].any?

    visible_text = Nokogiri::HTML5.fragment(processed_html.to_s).text.squish
    errors.add(:body_markdown, :blank) if visible_text.blank?
  end

  def safe_link_href?(raw_href)
    href = raw_href.to_s.strip
    return false if href.blank? || href.match?(/[\x00-\x1F\x7F]/)
    return true if href.start_with?("#")
    return true if href.start_with?("/") && !href.start_with?("//")

    uri = Addressable::URI.parse(href)
    scheme = uri.scheme&.downcase
    return false unless ALLOWED_LINK_SCHEMES.include?(scheme)
    return uri.path.present? if scheme == "mailto"

    uri.host.present?
  rescue Addressable::URI::InvalidURIError
    false
  end

  def purge_article
    return unless previously_new_record? || destroyed? || saved_changes.any?

    target_article = article || Article.select(:id, :path).find_by(id: article_id)
    return unless target_article

    EdgeCache::PurgeByKeyWorker.perform_async(
      target_article.record_key,
      [target_article.path, "#{target_article.path}/comments"],
    )
  end
end
