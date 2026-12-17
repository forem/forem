module Articles
  # Finds the organizations an article explicitly points readers at: an organization embed,
  # a link to the organization's page or posts on this Forem, or an @slug mention.
  # Users and organizations share one slug namespace, so a slug names at most one organization.
  #
  # Returns a Hash of organization id => Array of ArticleOrganizationReference source names.
  class OrganizationReferenceExtractor
    MAX_ORGANIZATIONS = 20
    SLUG = "[a-z0-9_-]{2,40}".freeze
    EMBED_REGEX = %r{\{%\s*(?:organization|org)\s+(?:\S*/)?(#{SLUG})\s*%\}}i
    MENTION_REGEX = %r{(?<![\w@/.`-])@(#{SLUG})(?![a-z0-9_-])}i
    RELATIVE_LINK_REGEX = %r{\]\(\s*/(#{SLUG})(?![a-z0-9_-])}i
    FENCED_CODE_REGEX = /^(```|~~~).*?^\1/m
    INLINE_CODE_REGEX = /`[^`\n]*`/

    def self.call(...)
      new(...).call
    end

    def initialize(article, domains: nil)
      @article = article
      @domains = domains || default_domains
    end

    def call
      text = strip_code(@article.body_markdown.to_s)
      return {} if text.blank?

      slugs_by_source = {
        "embed" => text.scan(EMBED_REGEX).flatten,
        "link" => text.scan(absolute_link_regex).flatten + text.scan(RELATIVE_LINK_REGEX).flatten,
        "mention" => text.scan(MENTION_REGEX).flatten
      }.transform_values { |slugs| slugs.map(&:downcase).uniq }

      all_slugs = slugs_by_source.values.flatten.uniq
      return {} if all_slugs.empty?

      ids_by_slug = Organization.where(slug: all_slugs).where.not(id: @article.organization_id)
        .limit(MAX_ORGANIZATIONS).pluck(:slug, :id).to_h

      slugs_by_source.each_with_object({}) do |(source, slugs), references|
        slugs.each do |slug|
          next unless (id = ids_by_slug[slug])

          (references[id] ||= []) << source
        end
      end
    end

    private

    def strip_code(markdown)
      markdown.gsub(FENCED_CODE_REGEX, "").gsub(INLINE_CODE_REGEX, "")
    end

    def absolute_link_regex
      hosts = @domains.map { |domain| Regexp.escape(domain) }.join("|")
      %r{https?://(?:www\.)?(?:#{hosts})/(#{SLUG})(?![a-z0-9_-])}i
    end

    def default_domains
      [Settings::General.app_domain, *Subforem.cached_domains].compact_blank.uniq
    end
  end
end
