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
end
