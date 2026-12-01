require "rails_helper"

RSpec.describe AgentPages::MarkdownRenderer do
  let(:document) do
    AgentPages::Document.build(
      canonical_url: "https://dev.to/author/sample-post",
      title: "Sample Post",
      content_type: "article",
      description: "A concise description.",
      body_markdown: "Paragraph one.\n\nParagraph two.\n\nParagraph three.",
      metadata: { author: "Jane Dev", reading_time_minutes: 3 },
      tags: %w[ruby webdev],
      published_at: Time.utc(2026, 11, 13, 10, 0, 0),
      updated_at: Time.utc(2026, 11, 13, 12, 0, 0),
      comments_markdown: "## Discussion (1 comments)\n\n### Reader\n\nGreat post!",
    )
  end

  let(:ad_unit) do
    AgentPages::AdUnit.build(
      source: "billboard",
      markdown: "**Sponsored:**\n\nTry [Example](https://example.com?bb=42).",
      placement: "after_paragraph:2",
      billboard_id: 42,
    )
  end

  describe ".render" do
    it "renders canonical marker, YAML front matter, title, inline ad, and comments" do
      output = described_class.render(document, ad_unit: ad_unit)
      expected_inline =
        "Paragraph two.\n\n**Sponsored:**\n\nTry [Example](https://example.com?bb=42).\n\nParagraph three."

      expect(output).to start_with("<!-- forem-agent-page: https://dev.to/author/sample-post -->\n\n---\n")
      expect(output).to include("title: Sample Post")
      expect(output).to include("canonical_url: https://dev.to/author/sample-post")
      expect(output).to include("content_type: article")
      expect(output).to include("# Sample Post")
      expect(output).to include(expected_inline)
      expect(output).to include("## Discussion (1 comments)")
    end
  end

  describe AgentPages::SlimHtmlRenderer do
    it "renders script-free semantic HTML with canonical link and inline ad aside" do
      output = described_class.render(document, ad_unit: ad_unit, preview: true)

      expect(output).to include("<!DOCTYPE html>")
      expect(output).to include('<link rel="canonical" href="https://dev.to/author/sample-post">')
      expect(output).to include('<meta name="robots" content="noindex, nofollow">')
      expect(output).to include("<h1>Sample Post</h1>")
      expect(output).to include('<aside data-forem-agent-ad="true" data-ad-source="billboard" data-billboard-id="42">')
      expect(output).not_to include("<script")
      expect(output).not_to include("<style")
    end

    it "strips scripts, styles, and inline event handlers from raw ad HTML" do
      unsafe_ad = AgentPages::AdUnit.build(
        source: "billboard",
        html: '<style>body{color:red}</style><script>alert(1)</script><p onclick="evil()">Sponsored: <a href="https://example.com">Link</a></p>',
        placement: "after_paragraph:1",
        billboard_id: 7,
      )

      output = described_class.render(document, ad_unit: unsafe_ad, preview: false)
      expect(output).not_to include("<script")
      expect(output).not_to include("<style")
      expect(output).not_to include("onclick")
      expect(output).not_to include("noindex")
      expect(output).to include("Sponsored:")
    end
  end

  describe AgentPages::HtmlConverter do
    it "strips YAML front matter and simplifies Forem Liquid embed tags" do
      raw = <<~MD
        ---
        title: Frontmatter Title
        tags: ruby
        ---

        Intro paragraph.

        {% youtube dQw4w9WgXcQ %}

        {% github forem/forem %}

        {% cta https://dev.to/challenges %} Join Now {% endcta %}
      MD

      result = described_class.normalize_article_markdown(raw)
      expect(result).not_to include("Frontmatter Title")
      expect(result).to include("Intro paragraph.")
      expect(result).to include("[YouTube Video](https://www.youtube.com/watch?v=dQw4w9WgXcQ)")
      expect(result).to include("[GitHub: forem/forem](https://github.com/forem/forem)")
      expect(result).to include("[Join Now](https://dev.to/challenges)")
    end

    it "strips scripts, styles, navs, and billboard containers from HTML" do
      html = <<~HTML
        <html><body>
          <nav>Top Nav</nav>
          <main>
            <h1>About Us</h1>
            <p>Clean body content.</p>
            <div data-display-unit="true">Ad chrome</div>
            <script>console.log("x")</script>
          </main>
        </body></html>
      HTML

      result = described_class.from_html(html, prefer_main_content: true)
      expect(result).to include("About Us")
      expect(result).to include("Clean body content.")
      expect(result).not_to include("Top Nav")
      expect(result).not_to include("Ad chrome")
      expect(result).not_to include("console.log")
    end
  end
end
