module Articles
  class OrganizationReferenceDocument
    ORGANIZATION_TAGS = %w[organization org].freeze
    CSS_AT_RULES = %w[apply charset container font-face import keyframes layer media namespace page property
                      supports tailwind].freeze
    PUNCTUATION = "(),;:!?[]{}\"“”‘’<>|…—–".freeze
    NAME_MAX_WORDS = 4

    def initialize(markdown, domains)
      @domains = domains.to_set { |domain| domain.downcase.delete_prefix("www.") }
      html = MarkdownProcessor::Parser.new(markdown).render_plain_markdown
      @document = Nokogiri::HTML.fragment(html)
      @document.css("code, pre, script, style, template").remove
    end

    def slugs_by_source
      {
        "embed" => embed_slugs,
        "link" => @document.css("a[href]").filter_map { |anchor| link_slug(anchor["href"]) },
        "mention" => mention_slugs
      }.transform_values(&:uniq)
    end

    def each_name_candidate
      prose.each_line do |line|
        words = line.split
        words.each_with_index do |word, start|
          next if word == word.downcase && word.count("0-9").zero?

          1.upto([NAME_MAX_WORDS, words.size - start].min) do |length|
            candidate = words[start, length].join(" ")
            yield candidate
            trimmed = candidate.delete_suffix(".").delete_suffix("'").delete_suffix("-")
            yield trimmed if trimmed != candidate
          end
        end
      end
    end

    private

    def embed_slugs
      ForemNative.extract_liquid_embed_tags(@document.text).filter_map do |tag, target, options|
        next unless ORGANIZATION_TAGS.include?(tag) && target == options

        slug = target.downcase
        valid_slug?(slug) ? slug : link_slug(target)
      end
    end

    def link_slug(url)
      uri = URI.parse(url)
      return unless uri.is_a?(URI::HTTP) && uri.host && !uri.userinfo

      host = uri.host.downcase.delete_prefix("www.")
      host = "#{host}:#{uri.port}" unless uri.port == uri.default_port
      return unless @domains.include?(host)

      parts = uri.path.downcase.delete_prefix("/").delete_suffix("/").split("/", -1)
      return unless parts.size == 1 || (parts.size == 2 && post_slug?(parts.last))

      parts.first if valid_slug?(parts.first)
    rescue URI::InvalidURIError
      nil
    end

    def post_slug?(slug)
      title, _, suffix = slug.rpartition("-")
      title.present? && title.count("^a-z0-9_-").zero? && suffix.present? && suffix.count("^a-z0-9").zero?
    end

    def valid_slug?(slug)
      slug.size.between?(2, 40) && slug.count("^a-z0-9_-").zero?
    end

    def prose
      @prose ||= @document.xpath(".//text()").filter_map do |node|
        next if node.parent.name == "a" && node.text == node.parent["href"]

        node.text.tr(PUNCTUATION, "\n")
      end.join("\n")
    end

    def mention_slugs
      prose.split.filter_map do |word|
        next unless word.start_with?("@")

        slug = word.delete_prefix("@").delete_suffix(".").downcase
        slug if valid_slug?(slug) && CSS_AT_RULES.exclude?(slug)
      end
    end
  end
end
