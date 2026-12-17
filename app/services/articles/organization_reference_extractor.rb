module Articles
  # Finds the organizations an article points readers at: an organization embed, a link to the
  # organization's page or posts on this Forem, an @slug mention, or, for verified organizations,
  # the organization's name written out in the text. Users and organizations share one slug
  # namespace, so a slug names at most one organization.
  #
  # Name matches are exact and case-sensitive ("Sentry", not "sentry"), skip code, and ignore
  # names that are also a supported tag ("Go", "Rust"), which read as topics rather than as the
  # organization. Explicit references fill the MAX_ORGANIZATIONS slots first.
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
    URL_REGEX = %r{https?://\S+|\]\([^)]*\)}
    WORD_REGEX = /[[:alnum:]][[:alnum:].+#&'-]*/
    NAME_MAX_WORDS = 4
    NAME_MIN_LENGTH = 3
    MAX_NAME_CANDIDATES = 5_000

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

      references = explicit_references(text)
      name_matches(text, references.keys).each { |id| (references[id] ||= []) << "plain_text" }
      references
    end

    private

    def explicit_references(text)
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

    # Explicitly referenced organizations keep their slot and also gain the plain_text source; other
    # organizations fill only the slots left over.
    def name_matches(text, explicit_ids)
      candidates = name_candidates(text)
      return [] if candidates.empty?

      matches = Organization.where(verified: true, name: candidates).where.not(id: @article.organization_id)
        .limit(MAX_ORGANIZATIONS + explicit_ids.size).pluck(:id, :name)
      topic_names = Tag.where(supported: true, name: matches.map { |_id, name| name.downcase }).pluck(:name)
      ids = matches.reject { |_id, name| topic_names.include?(name.downcase) }.map(&:first)

      (ids & explicit_ids) + (ids - explicit_ids).first([MAX_ORGANIZATIONS - explicit_ids.size, 0].max)
    end

    # Runs of one to NAME_MAX_WORDS words that start with a capital letter or digit, the shape an
    # organization's name takes in prose.
    def name_candidates(text)
      words = text.gsub(URL_REGEX, " ").scan(WORD_REGEX)
      candidates = Set.new
      words.each_index do |start|
        next unless words[start].match?(/\A[[:upper:][:digit:]]/)

        (1..NAME_MAX_WORDS).each do |length|
          break if start + length > words.size

          candidates << words[start, length].join(" ").sub(/[.'-]+\z/, "")
        end
        break if candidates.size >= MAX_NAME_CANDIDATES
      end
      candidates.select { |candidate| candidate.length >= NAME_MIN_LENGTH }
    end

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
