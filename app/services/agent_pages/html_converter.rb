module AgentPages
  # Converts Forem Markdown/Liquid content or arbitrary HTML fragments into clean,
  # agent-friendly Markdown with scripts, styles, and UI chrome stripped.
  class HtmlConverter
    FRONT_MATTER_PARSER = FrontMatterParser::Parser.new(:md)

    STRIP_SELECTORS = [
      "script",
      "style",
      "noscript",
      "template",
      "svg",
      "nav",
      "aside",
      "form",
      "button",
      "header.crayons-header",
      "footer.crayons-footer",
      ".highlight__panel",
      ".js-actions-panel",
      ".js-bb-c",
      ".js-billboard-container",
      ".crayons-bb",
      "[data-display-unit]",
      "[aria-hidden='true']",
      ".skip-content-link",
      ".screen-reader-only",
      ".crayons-modal",
      ".crayons-dropdown",
    ].join(", ").freeze

    MAIN_CONTENT_SELECTORS = %w[main #main-content article #page-content body].freeze

    class << self
      # Strips YAML front matter from an Article's raw `body_markdown` and expands common
      # Forem Liquid embed tags into readable Markdown links. Falls back to converting
      # `fallback_html` when `body_markdown` is blank.
      def normalize_article_markdown(body_markdown, fallback_html: nil)
        raw = body_markdown.to_s.strip
        return from_html(fallback_html) if raw.blank?

        content = raw.start_with?("---") || raw.getbyte(0).to_i >= 0x80 ? strip_front_matter(raw) : raw
        ForemNative.agent_pages_normalize_markdown_body(content) ||
          tidy_markdown(simplify_liquid_tags(content))
      end

      # Converts an HTML fragment or full HTML document into clean Markdown.
      def from_html(html, prefer_main_content: false)
        return "" if html.blank?

        str = html.to_s
        ForemNative.agent_pages_html_to_markdown(str, prefer_main_content: prefer_main_content) ||
          legacy_from_html(str, prefer_main_content: prefer_main_content)
      end

      # Converts an already-parsed Nokogiri::HTML::Document into clean Markdown so callers
      # falling back from ForemNative never parse the same HTML document twice.
      def from_nokogiri_doc(doc, prefer_main_content: false)
        root = select_content_root(doc, prefer_main_content: prefer_main_content)
        return "" unless root

        clean_dom!(root)

        markdown = ReverseMarkdown.config.with(github_flavored: true, unknown_tags: :bypass) do
          result = ReverseMarkdown::Converters.lookup(root.name).convert(root)
          ReverseMarkdown.cleaner.tidy(result)
        end

        tidy_markdown(markdown)
      end

      private

      def legacy_from_html(html, prefer_main_content: false)
        from_nokogiri_doc(Nokogiri::HTML(html), prefer_main_content: prefer_main_content)
      end

      def strip_front_matter(markdown)
        parsed = FRONT_MATTER_PARSER.call(markdown)
        parsed.content.to_s
      rescue StandardError
        markdown
      end

      def simplify_liquid_tags(markdown)
        return markdown unless markdown.include?("{%")

        ForemNative.agent_pages_simplify_liquid_tags(markdown) || legacy_simplify_liquid_tags(markdown)
      end

      def legacy_simplify_liquid_tags(markdown)
        masked, placeholders = mask_code_segments(markdown)
        replaced = replace_liquid_tags(masked)
        restore_code_segments(replaced, placeholders)
      end

      def mask_code_segments(markdown)
        nonce = SecureRandom.hex(8)
        placeholders = []
        masked = mask_fenced_code_blocks(markdown, nonce, placeholders)
        masked = mask_inline_code_spans(masked, nonce, placeholders)
        [masked, placeholders]
      end

      def mask_fenced_code_blocks(markdown, nonce, placeholders)
        output = []
        in_fence = false
        fence_char = nil
        fence_len = 0
        buffer = []

        markdown.lines.each do |line|
          if !in_fence && (match = line.match(/\A {0,3}(`{3,}|~{3,})/))
            fence_char = match[1][0]
            fence_len = match[1].length
            if fence_char == "`" && line[match.end(0)..].include?("`")
              output << line
              next
            end
            in_fence = true
            buffer = [line]
          elsif in_fence
            buffer << line
            if line.match?(/\A {0,3}#{Regexp.escape(fence_char)}{#{fence_len},}[ \t]*\r?\n?\z/)
              output << store_code_placeholder(buffer.join, nonce, placeholders)
              in_fence = false
              buffer = []
            end
          else
            output << line
          end
        end

        output << store_code_placeholder(buffer.join, nonce, placeholders) if in_fence && buffer.any?
        output.join
      end

      def mask_inline_code_spans(text, nonce, placeholders)
        result = +""
        cursor = 0

        while (open_match = /`+/.match(text, cursor))
          if escaped_delimiter?(text, open_match.begin(0))
            result << text[cursor..open_match.begin(0)]
            cursor = open_match.begin(0) + 1
            next
          end

          ticks = open_match[0]
          close_match = /(?<!`)#{Regexp.escape(ticks)}(?!`)/.match(text, open_match.end(0))

          unless close_match
            result << text[cursor...open_match.end(0)]
            cursor = open_match.end(0)
            next
          end

          result << text[cursor...open_match.begin(0)]
          span = text[open_match.begin(0)...close_match.end(0)]
          result << store_code_placeholder(span, nonce, placeholders)
          cursor = close_match.end(0)
        end

        result << text[cursor..]
        result
      end

      def escaped_delimiter?(text, index)
        backslashes = 0
        pos = index - 1
        while pos >= 0 && text[pos] == "\\"
          backslashes += 1
          pos -= 1
        end
        backslashes.odd?
      end

      def store_code_placeholder(segment, nonce, placeholders)
        token = "\u0000FOREM_CODE_#{nonce}_#{placeholders.length}\u0000"
        placeholders << [token, segment]
        token
      end

      def restore_code_segments(text, placeholders)
        restored = text
        placeholders.reverse_each do |token, segment|
          restored = restored.gsub(token) { segment }
        end
        restored
      end

      def replace_liquid_tags(markdown)
        result = markdown.dup
        # {% cta https://example.com %} Button label {% endcta %}
        result.gsub!(/\{%-?\s*cta\s+(\S+?)\s*-?%\}(.*?)\{%-?\s*endcta\s*-?%\}/im) do
          url = Regexp.last_match(1).delete("\"'")
          label = Regexp.last_match(2).strip.presence || url
          "[#{label}](#{url})"
        end
        # {% details Summary %} ... {% enddetails %}
        result.gsub!(/\{%-?\s*details\s+(.*?)\s*-?%\}/i) { "\n**#{Regexp.last_match(1).strip}**\n" }
        result.gsub!(/\{%-?\s*enddetails\s*-?%\}/i, "\n")
        # {% youtube VIDEO_ID %}
        result.gsub!(/\{%-?\s*youtube\s+([^\s%]+)\s*-?%\}/i) do
          id = Regexp.last_match(1).delete("\"'")
          "[YouTube Video](https://www.youtube.com/watch?v=#{id})"
        end
        # {% github owner/repo %}
        result.gsub!(/\{%-?\s*github\s+([^\s%]+)\s*-?%\}/i) do
          repo = Regexp.last_match(1).delete("\"'")
          url = repo.start_with?("http") ? repo : "https://github.com/#{repo}"
          "[GitHub: #{repo}](#{url})"
        end
        # {% gist URL_OR_ID %}
        result.gsub!(/\{%-?\s*gist\s+([^\s%]+)\s*-?%\}/i) do
          gist = Regexp.last_match(1).delete("\"'")
          url = gist.start_with?("http") ? gist : "https://gist.github.com/#{gist}"
          "[GitHub Gist](#{url})"
        end
        # {% embed URL %} / {% link URL %} / {% podcast URL %} / etc.
        embed_tag_names = %w[
          embed link podcast vimeo codepen codesandbox slideshare stackblitz
          twitch twitter tweet bluesky mastodon reddit spotify loom
        ].join("|")
        result.gsub!(/\{%-?\s*(?:#{embed_tag_names})\s+([^\s%]+)[^%]*%\}/i) do
          target = Regexp.last_match(1).delete("\"'")
          target.start_with?("http://", "https://", "/") ? "[#{target}](#{target})" : target
        end
        result
      end

      def select_content_root(doc, prefer_main_content:)
        if prefer_main_content
          MAIN_CONTENT_SELECTORS.each do |selector|
            node = doc.at_css(selector)
            return node if node
          end
          doc.root
        else
          doc.at_css("body") || doc.root
        end
      end

      def clean_dom!(root)
        root.css(STRIP_SELECTORS).remove

        root.css("iframe").each do |iframe|
          src = iframe["src"].to_s.strip
          if src.start_with?("http://", "https://")
            link = Nokogiri::XML::Node.new("p", root.document)
            anchor = Nokogiri::XML::Node.new("a", root.document)
            anchor["href"] = src
            anchor.content = src
            link.add_child(anchor)
            iframe.replace(link)
          else
            iframe.remove
          end
        end

        root.css("a.anchor").remove
      end

      def tidy_markdown(markdown)
        str = markdown.to_s
        ForemNative.agent_pages_tidy_markdown(str) || legacy_tidy_markdown(str)
      end

      def legacy_tidy_markdown(markdown)
        markdown
          .to_s
          .gsub("\r\n", "\n")
          .tr("\u00A0", " ")
          .gsub(/^[ \t]+$/, "")
          .gsub(/([ \t]+)\n/) { Regexp.last_match(1).end_with?("  ") ? "  \n" : "\n" }
          .gsub(/\n{3,}/, "\n\n")
          .strip
      end
    end
  end
end
