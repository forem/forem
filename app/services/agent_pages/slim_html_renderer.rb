module AgentPages
  # Renders an AgentPages::Document (with an optional AdUnit) into a minimal,
  # script-free, style-free semantic HTML5 document for HTML-preferring AI agents
  # (e.g. Google AI fetchers, Accept: text/html clients) and `?agent_view=html` previews.
  class SlimHtmlRenderer
    MARKDOWN_EXTENSIONS = {
      autolink: true,
      fenced_code_blocks: true,
      no_intra_emphasis: true,
      strikethrough: true,
      tables: true
    }.freeze

    ALLOWED_AD_TAGS = %w[
      p br a strong b em i u s del code pre ul ol li blockquote
      h1 h2 h3 h4 h5 h6 hr span div img figure figcaption small sup sub
      table thead tbody tr th td
    ].freeze

    ALLOWED_AD_ATTRIBUTES = %w[href src alt title rel target width height].freeze
    URL_ATTRIBUTES = %w[href src].freeze
    ALLOWED_HREF_SCHEMES = %w[http https mailto].freeze
    ALLOWED_SRC_SCHEMES = %w[http https].freeze
    AD_HTML_SANITIZER = Rails::HTML5::SafeListSanitizer.new
    AD_HTML_SCRUBBER = Rails::HTML::PermitScrubber.new.tap do |scrubber|
      scrubber.tags = ALLOWED_AD_TAGS
      scrubber.attributes = ALLOWED_AD_ATTRIBUTES
    end.freeze

    def self.render(document, ad_unit: nil, preview: false)
      new(document, ad_unit: ad_unit, preview: preview).render
    end

    def initialize(document, ad_unit: nil, preview: false)
      @document = document
      @ad_unit = ad_unit
      @preview = preview
    end

    def render
      body_html = render_markdown(@document.body_markdown)
      comments_html = @document.comments_markdown.present? ? render_markdown(@document.comments_markdown) : ""
      footer_html = @document.footer_markdown.present? ? render_markdown(@document.footer_markdown) : ""

      native_render(body_html, comments_html, footer_html) ||
        legacy_render(body_html, comments_html, footer_html)
    end

    private

    def native_render(body_html, comments_html, footer_html)
      ad_fragment = ad_html_fragment
      target = ad_fragment.present? ? parse_target_paragraph(@ad_unit.placement) : 0
      pub = @document.published_at&.utc
      author = @document.metadata[:author].presence || @document.metadata["author"].presence

      payload = [
        I18n.locale.to_s,
        @document.title.to_s,
        @document.canonical_url&.to_s,
        @document.description&.to_s,
        @preview ? true : false,
        @document.tags.map(&:to_s),
        author&.to_s,
        pub&.iso8601,
        pub&.strftime("%Y-%m-%d"),
        body_html,
        ad_fragment,
        target,
        comments_html,
        footer_html,
      ]
      ForemNative.agent_pages_render_slim_html_document(payload)
    end

    def legacy_render(body_html, comments_html, footer_html)
      body_html = insert_ad_html(body_html) if ad_html_fragment.present?

      <<~HTML
        <!DOCTYPE html>
        <html lang="#{escape_attr(I18n.locale.to_s)}">
        <head>
        <meta charset="utf-8">
        <title>#{escape_html(@document.title)}</title>
        #{canonical_link_tag}#{description_meta_tag}#{robots_meta_tag}#{tags_meta_tag}</head>
        <body>
        <main>
        <article>
        <header>
        <h1>#{escape_html(@document.title)}</h1>
        #{metadata_html}</header>
        #{body_html}
        </article>
        #{comments_section_html(comments_html)}#{footer_section_html(footer_html)}</main>
        </body>
        </html>
      HTML
    end

    def render_markdown(markdown)
      return "" if markdown.blank?

      renderer = Redcarpet::Render::HTML.new(filter_html: true, safe_links_only: true)
      Redcarpet::Markdown.new(renderer, **MARKDOWN_EXTENSIONS).render(markdown).strip
    end

    def ad_html_fragment
      return @ad_html_fragment if defined?(@ad_html_fragment)

      @ad_html_fragment = if @ad_unit.nil?
                            nil
                          elsif @ad_unit.html.present?
                            wrap_ad_html(sanitize_slim_html(@ad_unit.html))
                          elsif @ad_unit.markdown.present?
                            wrap_ad_html(render_markdown(@ad_unit.markdown))
                          end
    end

    def wrap_ad_html(inner_html)
      return if inner_html.blank?

      attrs = ['data-forem-agent-ad="true"']
      attrs << %(data-ad-source="#{escape_attr(@ad_unit.source)}") if @ad_unit.source.present?
      attrs << %(data-billboard-id="#{escape_attr(@ad_unit.billboard_id.to_s)}") if @ad_unit.billboard_id.present?
      "<aside #{attrs.join(' ')}>\n#{inner_html}\n</aside>"
    end

    def sanitize_slim_html(html)
      raw = html.to_s
      ForemNative.agent_pages_sanitize_ad_html(raw) || legacy_sanitize_slim_html(raw)
    end

    def legacy_sanitize_slim_html(raw)
      cleaned = AD_HTML_SANITIZER.sanitize(raw, scrubber: AD_HTML_SCRUBBER).to_s
      return cleaned.strip unless cleaned.include?("href") || cleaned.include?("src") || cleaned.include?("<pre")

      frag = Nokogiri::HTML5.fragment(cleaned)
      scrub_disallowed_urls!(frag)
      frag.to_html.strip
    end

    def scrub_disallowed_urls!(fragment)
      fragment.css("*").each do |node|
        URL_ATTRIBUTES.each do |attr_name|
          attr = node.attribute(attr_name)
          next unless attr

          allowed_schemes = attr_name == "href" ? ALLOWED_HREF_SCHEMES : ALLOWED_SRC_SCHEMES
          attr.remove unless safe_ad_url?(attr.value, allowed_schemes: allowed_schemes)
        end
      end
    end

    def safe_ad_url?(raw_url, allowed_schemes:)
      normalized = raw_url.to_s.gsub(/[\x00-\x1F\x7F]+/, "").strip
      return false if normalized.blank? || normalized.start_with?("//")

      uri = URI.parse(normalized)
      return true if uri.scheme.nil?

      allowed_schemes.include?(uri.scheme.downcase)
    rescue URI::InvalidURIError
      false
    end

    def insert_ad_html(body_html)
      target = parse_target_paragraph(@ad_unit.placement)
      return "#{ad_html_fragment}\n#{body_html}" if body_html.blank? || target <= 0

      ForemNative.agent_pages_insert_html_ad(body_html, ad_html_fragment, target) ||
        legacy_insert_ad_html(body_html, target)
    end

    def legacy_insert_ad_html(body_html, target)
      fragment = Nokogiri::HTML5.fragment(body_html)
      paragraphs = fragment.children.select { |node| node.element? && node.name == "p" && node.text.strip.present? }

      if paragraphs.length >= target
        paragraphs[target - 1].add_next_sibling("\n#{ad_html_fragment}\n")
      else
        fragment.add_child("\n#{ad_html_fragment}")
      end

      fragment.to_html.strip
    end

    def parse_target_paragraph(placement)
      if placement.present? && (match = placement.to_s.match(/\Aafter_paragraph:(\d+)\z/i))
        return match[1].to_i
      end

      Config.insert_after_paragraph
    end

    def canonical_link_tag
      return "" if @document.canonical_url.blank?

      %(<link rel="canonical" href="#{escape_attr(@document.canonical_url)}">\n)
    end

    def description_meta_tag
      return "" if @document.description.blank?

      %(<meta name="description" content="#{escape_attr(@document.description)}">\n)
    end

    def robots_meta_tag
      return "" unless @preview

      %(<meta name="robots" content="noindex, nofollow">\n)
    end

    def tags_meta_tag
      return "" if @document.tags.empty?

      %(<meta name="keywords" content="#{escape_attr(@document.tags.join(', '))}">\n)
    end

    def metadata_html
      items = []
      if @document.metadata[:author].present? || @document.metadata["author"].present?
        author = @document.metadata[:author] || @document.metadata["author"]
        items << "By #{escape_html(author)}"
      end
      if @document.published_at.present?
        iso = escape_attr(@document.published_at.utc.iso8601)
        label = escape_html(@document.published_at.utc.strftime("%Y-%m-%d"))
        items << %(<time datetime="#{iso}">#{label}</time>)
      end
      if @document.tags.any?
        items << "Tags: #{escape_html(@document.tags.map { |t| "##{t}" }.join(', '))}"
      end
      return "" if items.empty?

      "<p>#{items.join(' · ')}</p>\n"
    end

    def comments_section_html(comments_html)
      return "" if comments_html.blank?

      "<section aria-label=\"Discussion\">\n#{comments_html}\n</section>\n"
    end

    def footer_section_html(footer_html)
      return "" if footer_html.blank?

      "<footer>\n#{footer_html}\n</footer>\n"
    end

    def escape_html(value)
      ERB::Util.html_escape(value.to_s)
    end

    def escape_attr(value)
      ERB::Util.html_escape(value.to_s)
    end
  end
end
