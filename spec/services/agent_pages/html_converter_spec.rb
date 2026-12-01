require "rails_helper"

RSpec.describe AgentPages::HtmlConverter do
  describe ".normalize_article_markdown" do
    it "expands Liquid tags outside code while keeping tags inside fenced blocks and inline code literal" do
      markdown = <<~MD
        Check out this video:

        {% youtube abc123 %}

        Use inline `{% youtube inline_id %}` or a fenced example:

        ```markdown
        {% youtube fenced_id %}
        {% cta https://example.com %} Keep Literal {% endcta %}
        ```

        ~~~liquid
        {% github forem/forem %}
        ~~~

        And expand this real link: {% github forem/forem %}
      MD

      result = described_class.normalize_article_markdown(markdown)

      expect(result).to include("[YouTube Video](https://www.youtube.com/watch?v=abc123)")
      expect(result).to include("`{% youtube inline_id %}`")
      expect(result).to include("{% youtube fenced_id %}")
      expect(result).to include("{% cta https://example.com %} Keep Literal {% endcta %}")
      expect(result).to include("~~~liquid\n{% github forem/forem %}\n~~~")
      expect(result).to include("And expand this real link: [GitHub: forem/forem](https://github.com/forem/forem)")
    end

    it "preserves two-space Markdown hard line breaks while stripping insignificant trailing whitespace" do
      markdown = "First line  \nSecond line \nThird line\t\n   \nFourth line"

      result = described_class.normalize_article_markdown(markdown)

      expect(result).to eq("First line  \nSecond line\nThird line\n\nFourth line")
    end

    it "does not treat backslash-escaped backticks as inline code-span openers" do
      markdown = 'A \` marker. {% youtube abc123 %} Use `{% youtube stayed_literal %}`.'

      result = described_class.normalize_article_markdown(markdown)

      expect(result).to include("[YouTube Video](https://www.youtube.com/watch?v=abc123)")
      expect(result).to include("`{% youtube stayed_literal %}`")
    end
  end

  describe ".from_html" do
    it "selects content roots in priority order (main before body) when prefer_main_content is true" do
      html = <<~HTML
        <html>
          <body>
            <div class="chrome">Outside chrome</div>
            <main><p>Primary article content</p></main>
          </body>
        </html>
      HTML

      result = described_class.from_html(html, prefer_main_content: true)

      expect(result).to include("Primary article content")
      expect(result).not_to include("Outside chrome")
    end
  end
end
