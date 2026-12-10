require "rails_helper"

RSpec.describe AgentPages::SlimHtmlRenderer do
  let(:document) do
    AgentPages::Document.build(
      canonical_url: "https://dev.to/author/test-post",
      title: "Slim HTML Test",
      content_type: "article",
      body_markdown: "First paragraph.\n\nSecond paragraph.",
    )
  end

  let(:ad_html) do
    <<~HTML
      <p>
        <a href="javascript:alert(document.domain)" onclick="evil()">Bad JS</a>
        <a href="java&#x09;script:alert(1)">Obfuscated JS</a>
        <a href="data:text/html,&lt;script&gt;alert(1)&lt;/script&gt;">Bad Data</a>
        <a href="//evil.example.com/phish">Protocol Relative</a>
        <a href="https://partner.example.com/offer?bb=7">Safe HTTPS</a>
        <a href="mailto:hello@example.com">Safe Mailto</a>
        <a href="/offers/7?bb=7">Safe Relative</a>
        <img src="data:image/svg+xml;base64,PHN2Zz4=" alt="bad">
        <img src="https://cdn.example.com/logo.png" alt="good">
      </p>
      <script>alert(1)</script>
      <svg onload="alert(1)"></svg>
      <iframe src="https://evil.example.com"></iframe>
    HTML
  end

  let(:rendered) do
    ad_unit = AgentPages::AdUnit.build(source: "partner", html: ad_html, placement: "after_paragraph:1")
    described_class.render(document, ad_unit: ad_unit)
  end

  it "strips disallowed tags, event handlers, and unsafe href/src URL schemes from raw ad HTML" do
    expect(rendered).not_to include("javascript:")
    expect(rendered).not_to include("onclick")
    expect(rendered).not_to include("data:text/html")
    expect(rendered).not_to include("data:image/svg+xml")
    expect(rendered).not_to include("//evil.example.com")
    expect(rendered).not_to include("<script")
    expect(rendered).not_to include("<svg")
    expect(rendered).not_to include("<iframe")
  end

  it "preserves safe http, https, mailto, and relative URLs in sanitized ad HTML" do
    expect(rendered).to include('href="https://partner.example.com/offer?bb=7"')
    expect(rendered).to include('href="mailto:hello@example.com"')
    expect(rendered).to include('href="/offers/7?bb=7"')
    expect(rendered).to include('src="https://cdn.example.com/logo.png"')
  end

  it "inserts ad after the target non-empty paragraph and skips extra DOM scrub when ad has no URLs" do
    plain_ad = AgentPages::AdUnit.build(source: "partner", html: "<p><strong>Plain Sponsor</strong></p>",
                                        placement: "after_paragraph:1")
    output = described_class.render(document, ad_unit: plain_ad)

    expected_aside = <<~HTML.chomp
      <p>First paragraph.</p>
      <aside data-forem-agent-ad="true" data-ad-source="partner">
      <p><strong>Plain Sponsor</strong></p>
      </aside>
    HTML
    expect(output).to include(expected_aside)
    expect(output.index("Plain Sponsor")).to be < output.index("Second paragraph.")
  end

  it "preserves double-parse leading newline normalization for <pre> ad HTML" do
    pre_ad = AgentPages::AdUnit.build(source: "partner", html: "<pre>\n\nX</pre>", placement: "after_paragraph:0")
    output = described_class.render(document, ad_unit: pre_ad)

    expect(output).to include("<pre>X</pre>")
  end

  it "renders metadata, preview robots tag, comments, and footer identically to legacy_render" do
    rich_doc = AgentPages::Document.build(
      canonical_url: "https://dev.to/author/rich-post?ref=1&x=2",
      title: "Rich & <Escaped> Title",
      description: 'Summary with "quotes"',
      content_type: "article",
      body_markdown: "First paragraph.\n\nSecond paragraph.",
      comments_markdown: "Great **discussion**!",
      footer_markdown: "More at [DEV](https://dev.to).",
      tags: %w[ruby rust],
      published_at: Time.utc(2026, 5, 1, 12, 0, 0),
      metadata: { author: "Ada O'Lovelace" },
    )
    ad = AgentPages::AdUnit.build(source: "partner", html: '<p><a href="https://dev.to/offer">Offer</a></p>',
                                  placement: "after_paragraph:1")
    renderer = described_class.new(rich_doc, ad_unit: ad, preview: true)
    body_html = renderer.__send__(:render_markdown, rich_doc.body_markdown)
    comments_html = renderer.__send__(:render_markdown, rich_doc.comments_markdown)
    footer_html = renderer.__send__(:render_markdown, rich_doc.footer_markdown)

    expect(renderer.render).to eq(renderer.__send__(:legacy_render, body_html, comments_html, footer_html))
  end
end
