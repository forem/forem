module Articles
  # Finds the organizations an article points readers at: an organization embed, a full URL to the
  # organization's page or one of its posts on this Forem, an @slug mention, or, for verified
  # organizations, the organization's name written out in the text. Users and organizations share
  # one slug namespace, so a slug names at most one organization.
  #
  # Relative links are ignored because cross-posted Markdown keeps links into the author's own
  # site ("/pricing", "/go/vendor"). "@slug.tld" is an email domain, "@scope/package" an npm package and
  # "@keyframes" a CSS at-rule, so none of them is a mention.
  # Only verified organizations and organizations with posts are referenced, so placeholder and
  # squatted slugs ("username", "gmail") never earn a card.
  #
  # Name matches are exact and case-sensitive ("Sentry", not "sentry"), skip code, and ignore
  # names that are also a supported tag ("Go", "Rust"), which read as topics rather than as the
  # organization. Explicit references fill the MAX_ORGANIZATIONS slots first.
  #
  # Returns a Hash of organization id => Array of ArticleOrganizationReference source names.
  class OrganizationReferenceExtractor
    MAX_ORGANIZATIONS = 20
    MAX_EXPLICIT_SLUGS = 500
    SLUG = "[a-z0-9_-]{2,40}".freeze
    EMBED_REGEX = %r{\{%\s*(?:organization|org)\s+(?:\S*/)?(#{SLUG})\s*%\}}i
    MENTION_REGEX = %r{(?<![\w@/.`-])@(#{SLUG})(?![a-z0-9_-])(?![./][a-z])}i
    NON_MENTION_SLUGS = %w[apply charset container font-face import keyframes layer media namespace page property
                           supports tailwind].freeze
    OPENING_BACKTICK_FENCE = /\A {0,3}(`{3,})[^`]*\z/
    OPENING_TILDE_FENCE = /\A {0,3}(~{3,})/
    INDENTED_CODE_LINE = /\A(?: {4,}|\t)(?![-*+]\s|\d+\.\s)/
    LIST_ITEM_LINE = /\A {0,3}(?:[-*+]\s|\d+\.\s)/
    URL_REGEX = %r{https?://\S+|\]\([^)]*\)}
    SEGMENT_BOUNDARY = /[^[:alnum:].+#&'\- \t]+/
    WORD_TOKEN = /\A[[:alnum:]][[:alnum:].+#&'-]*\z/
    TRAILING_PUNCTUATION = /[.'-]+\z/
    NAME_MAX_WORDS = 4
    NAME_MIN_LENGTH = 3
    VERIFIED_ORG_NAMES_CACHE_KEY = "articles/verified_org_names".freeze
    VERIFIED_ORG_NAMES_TTL = 5.minutes

    def self.call(...)
      new(...).call
    end

    def self.default_domains
      [Settings::General.app_domain, *Subforem.cached_domains].compact_blank.uniq
    end

    def self.verified_org_names
      return fetch_verified_org_names if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

      MemoryFirstCache.fetch(
        VERIFIED_ORG_NAMES_CACHE_KEY,
        memory_expires_in: VERIFIED_ORG_NAMES_TTL,
        redis_expires_in: VERIFIED_ORG_NAMES_TTL,
      ) { fetch_verified_org_names }
    end

    def self.fetch_verified_org_names
      rows = Organization.where(verified: true).pluck(:id, :name)
      return {} if rows.empty?

      topic_names = Tag.where(supported: true, name: rows.map { |_id, name| name.downcase }.uniq)
        .pluck(:name).to_set

      rows.each_with_object({}) do |(id, name), map|
        next if name.blank? || name.length < NAME_MIN_LENGTH
        next if topic_names.include?(name.downcase)

        (map[name] ||= []) << id
      end
    end
    private_class_method :fetch_verified_org_names

    def initialize(article, domains: nil, verified_org_names: nil)
      @article = article
      @domains = domains || self.class.default_domains
      @verified_org_names = verified_org_names || self.class.verified_org_names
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
      slugs_by_source = extract_slugs_by_source(text)
      all_slugs = slugs_by_source.values.flatten.uniq.first(MAX_EXPLICIT_SLUGS)
      return {} if all_slugs.empty?

      ids_by_slug = resolve_organization_ids(all_slugs)
      collect_explicit_references(slugs_by_source, ids_by_slug)
    end

    def extract_slugs_by_source(text)
      link_slugs = @domains.empty? ? [] : text.scan(absolute_link_regex).flatten

      {
        "embed" => text.scan(EMBED_REGEX).flatten,
        "link" => link_slugs,
        "mention" => text.scan(MENTION_REGEX).flatten.reject { |slug| NON_MENTION_SLUGS.include?(slug.downcase) }
      }.transform_values { |slugs| slugs.map(&:downcase).uniq }
    end

    def resolve_organization_ids(slugs)
      scope = Organization.where(verified: true).or(Organization.where(articles_count: 1..))
      scope = scope.where.not(id: @article.organization_id) if @article.organization_id
      resolved = scope.where(slug: slugs).pluck(:slug, :id).to_h

      %i[old_slug old_old_slug].each do |column|
        remaining = slugs - resolved.keys
        break if remaining.empty?

        scope.where(column => remaining).pluck(column, :id).each do |legacy_slug, id|
          resolved[legacy_slug] ||= id
        end
      end

      resolved
    end

    def collect_explicit_references(slugs_by_source, ids_by_slug)
      slugs_by_source.each_with_object({}) do |(source, slugs), references|
        slugs.each do |slug|
          id = ids_by_slug[slug]
          next unless id
          next if !references.key?(id) && references.size >= MAX_ORGANIZATIONS

          sources = (references[id] ||= [])
          sources << source unless sources.include?(source)
        end
      end
    end

    # Explicitly referenced organizations keep their slot and also gain the plain_text source; other
    # organizations fill only the slots left over.
    def name_matches(text, explicit_ids)
      return [] if @verified_org_names.empty?

      ids = matched_verified_org_ids(text)
      (ids & explicit_ids) + (ids - explicit_ids).first([MAX_ORGANIZATIONS - explicit_ids.size, 0].max)
    end

    def matched_verified_org_ids(text)
      matched = []
      seen = Set.new

      each_name_candidate(text) do |candidate|
        org_ids = @verified_org_names[candidate]
        next unless org_ids

        org_ids.each do |id|
          next if id == @article.organization_id || !seen.add?(id)

          matched << id
        end
      end

      matched
    end

    # Yields contiguous space-separated runs of one to NAME_MAX_WORDS words whose first word
    # contains a capital letter or digit (e.g. "Sentry", "Temporal Technologies", "eBay", "1Password").
    def each_name_candidate(text, &block)
      text.gsub(URL_REGEX, "\n").split(SEGMENT_BOUNDARY).each do |segment|
        words = segment.split(/[ \t]+/).grep(WORD_TOKEN)
        next if words.empty?

        yield_segment_candidates(words, &block)
      end
    end

    def yield_segment_candidates(words)
      words.each_index do |start|
        next unless words[start].match?(/[[:upper:][:digit:]]/)

        (1..NAME_MAX_WORDS).each do |length|
          break if start + length > words.size

          raw = words[start, length].join(" ")
          yield raw if raw.length >= NAME_MIN_LENGTH
          trimmed = raw.sub(TRAILING_PUNCTUATION, "")
          yield trimmed if trimmed != raw && trimmed.length >= NAME_MIN_LENGTH
        end
      end
    end

    def strip_code(markdown)
      strip_inline_code(strip_block_code(markdown))
    end

    def strip_block_code(markdown)
      fence_char = nil
      fence_len = 0
      prev_blank = true
      in_indented = false
      in_list = false

      markdown.each_line.map do |line|
        stripped = line.chomp
        if fence_char
          fence_char = nil if closing_fence?(stripped, fence_char, fence_len)
          next "\n"
        end

        if (match = stripped.match(OPENING_BACKTICK_FENCE) || stripped.match(OPENING_TILDE_FENCE))
          fence_char = match[1][0]
          fence_len = match[1].length
          in_indented = false
          prev_blank = true
          next "\n"
        end

        if stripped.blank?
          prev_blank = true
          next line
        end

        if (prev_blank || in_indented) && !in_list && stripped.match?(INDENTED_CODE_LINE)
          in_indented = true
          prev_blank = false
          next "\n"
        end

        in_indented = false
        in_list = stripped.match?(LIST_ITEM_LINE) ? true : (in_list && stripped.start_with?("  ", "\t"))
        prev_blank = false
        line
      end.join
    end

    def closing_fence?(line, fence_char, fence_len)
      line.match?(/\A {0,3}#{Regexp.escape(fence_char)}{#{fence_len},}[ \t]*\z/)
    end

    def strip_inline_code(text)
      return text unless text.include?("`")

      text.split(/(\r?\n[ \t]*\r?\n)/).map do |segment|
        segment.include?("`") ? strip_backtick_spans(segment) : segment
      end.join
    end

    def strip_backtick_spans(segment)
      runs = []
      segment.scan(/`+/) { runs << [Regexp.last_match.begin(0), Regexp.last_match[0].length] }
      return segment if runs.size < 2

      by_len = Hash.new { |h, k| h[k] = [] }
      runs.each_with_index { |(_start, len), idx| by_len[len] << idx }

      replace_matched_backtick_spans(segment, runs, by_len)
    end

    def replace_matched_backtick_spans(segment, runs, by_len)
      out = +""
      pos = 0
      run_idx = 0
      while run_idx < runs.size
        start, len = runs[run_idx]
        if start < pos
          run_idx += 1
          next
        end

        close_run_idx = by_len[len].bsearch { |i| i > run_idx }
        if close_run_idx
          out << segment[pos...start] << " "
          pos = runs[close_run_idx][0] + len
          run_idx = close_run_idx + 1
        else
          run_idx += 1
        end
      end
      out << segment[pos..]
    end

    def absolute_link_regex
      hosts = @domains.map { |domain| Regexp.escape(domain) }.join("|")
      %r{https?://(?:www\.)?(?:#{hosts})/(#{SLUG})(?:/[a-z0-9_-]*-[a-z0-9]+)?/?(?![\w/-])}i
    end
  end
end
