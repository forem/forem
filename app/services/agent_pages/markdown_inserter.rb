module AgentPages
  # Inserts an ad/billboard Markdown block verbatim into a Markdown body at the
  # requested paragraph position while respecting fenced code blocks (` ``` ` / `~~~`)
  # and skipping headings so ads never split code snippets or headings.
  class MarkdownInserter
    FENCE_REGEX = /\A[ \t]*(`{3,}|~{3,})/

    def self.insert(body_markdown, ad_block, placement: nil)
      new(body_markdown, ad_block, placement: placement).insert
    end

    def initialize(body_markdown, ad_block, placement: nil)
      @body_markdown = body_markdown.to_s
      @ad_block = ad_block.to_s.strip
      @target_paragraph = parse_placement(placement)
    end

    def insert
      return @body_markdown if @ad_block.blank?
      return @ad_block if @body_markdown.blank?
      return "#{@ad_block}\n\n#{@body_markdown}" if @target_paragraph <= 0

      ForemNative.agent_pages_insert_markdown_ad(@body_markdown, @ad_block, @target_paragraph) ||
        legacy_insert
    end

    private

    def legacy_insert
      blocks = split_markdown_blocks(@body_markdown)
      seen_paragraphs = 0
      insert_index = blocks.length

      blocks.each_with_index do |block, idx|
        next unless body_paragraph?(block)

        seen_paragraphs += 1
        if seen_paragraphs == @target_paragraph
          insert_index = idx + 1
          break
        end
      end

      blocks.insert(insert_index, @ad_block)
      blocks.join("\n\n")
    end

    def parse_placement(placement)
      if placement.present? && (match = placement.to_s.match(/\Aafter_paragraph:(\d+)\z/i))
        return match[1].to_i
      end

      Config.insert_after_paragraph
    end

    # Groups lines into top-level blocks separated by blank lines, keeping fenced
    # code blocks intact even if they contain blank lines.
    def split_markdown_blocks(markdown)
      blocks = []
      current = []
      fence_char = nil
      fence_len = 0

      markdown.gsub("\r\n", "\n").each_line do |raw_line|
        line = raw_line.chomp

        if fence_char
          current << line
          if line.match?(/\A[ \t]*#{Regexp.escape(fence_char)}{#{fence_len},}[ \t]*\z/)
            fence_char = nil
            fence_len = 0
          end
          next
        end

        if (match = FENCE_REGEX.match(line))
          fence_char = match[1][0]
          fence_len = match[1].length
          current << line
          next
        end

        if line.strip.empty?
          if current.any?
            blocks << current.join("\n")
            current = []
          end
        else
          current << line
        end
      end

      blocks << current.join("\n") if current.any?
      blocks
    end

    # Headings, horizontal rules, HTML comments, and fenced code blocks are not
    # counted as body paragraphs.
    def body_paragraph?(block)
      trimmed = block.strip
      return false if trimmed.empty?
      return false if trimmed.start_with?("#", "```", "~~~", "<!--")
      return false if trimmed.match?(/\A(?:-{3,}|\*{3,}|_{3,})\z/)

      true
    end
  end
end
