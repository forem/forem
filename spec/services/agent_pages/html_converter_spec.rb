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

    it "transparently falls back to legacy Nokogiri parsing on malformed HTML" do
      malformed = "<main><p>Unclosed paragraph <div>block inside p</div></main>"

      result = described_class.from_html(malformed, prefer_main_content: true)

      expect(result).to include("Unclosed paragraph")
      expect(result).to include("block inside p")
    end

    it "matches legacy Nokogiri output on tricky edge cases (BOM, control chars, comments, opaque roots, fragments)" do
      tricky_cases = [
        ["\uFEFF<p>Help</p>", false],
        ["<p>A\x01B</p>", false],
        ["<html><p>Intro</p><body><p>Details</p></body></html>", false],
        ["Overview<div>Details</div>", false],
        ["<p>A<!-- note --!>B<!-- end -->C</p>", false],
        ["<body><hr.note><p>Text</p></body>", false],
        ['<iframe id="main-content" src="https://example.com">Fallback copy</iframe><article>Page</article>', true],
        ['<template id="main-content"><p>Offline</p></template><article>Page</article>', true],
        [
          '<p>Watch!</p><template><span>Unused</span></template>' \
          '<main><img src="/logo"><a href="/docs">Docs</a></main>',
          true,
        ],
        ["<body><template><!-- </template><p>Internal</p><template> --></template><p>Visible</p></body>", false],
        ["<pre class=\"brush: none\nbrush: ruby;\">puts 1</pre>", false],
      ]

      tricky_cases.each do |html, prefer_main|
        expect(described_class.from_html(html, prefer_main_content: prefer_main))
          .to eq(described_class.__send__(:legacy_from_html, html, prefer_main_content: prefer_main)),
              "end-to-end mismatch for #{html.inspect} (prefer_main=#{prefer_main})"
      end
    end
  end

  describe AgentPages::Builders::HtmlFallbackBuilder do
    it "extracts metadata and main-content Markdown in a single pass" do
      html = <<~HTML
        <!DOCTYPE html>
        <html>
          <head>
            <title>Events Calendar</title>
            <meta name="description" content="Upcoming community events">
            <link rel="canonical" href="https://dev.to/events">
          </head>
          <body>
            <nav>Nav chrome</nav>
            <main><h1>Events</h1><p>Join us soon.</p></main>
          </body>
        </html>
      HTML

      doc = described_class.build(html: html, canonical_url: "https://dev.to/fallback")

      expect(doc.title).to eq("Events Calendar")
      expect(doc.description).to eq("Upcoming community events")
      expect(doc.canonical_url).to eq("https://dev.to/events")
      expect(doc.body_markdown).to eq("# Events\n\nJoin us soon.")
    end

    it "falls back cleanly to a single Nokogiri parse on malformed HTML" do
      html = "<html><head><title>Broken Page</title></head><body><main><p>Open <div>inner</div></main></body></html>"

      doc = described_class.build(html: html, canonical_url: "https://dev.to/broken")

      expect(doc.title).to eq("Broken Page")
      expect(doc.canonical_url).to eq("https://dev.to/broken")
      expect(doc.body_markdown).to include("Open")
      expect(doc.body_markdown).to include("inner")
    end

    it "keeps whitespace-only bodies empty on the legacy fallback path" do
      allow(ForemNative).to receive(:agent_pages_extract_html_fallback).and_return(nil)

      doc = described_class.build(html: "\u00A0", canonical_url: "https://dev.to/blank", fallback_title: "Blank")

      expect(doc.title).to eq("Blank")
      expect(doc.body_markdown).to eq("")
    end
  end
end
