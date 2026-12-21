require "rails_helper"

RSpec.describe Pages::EmbedHtmlWrapper do
  describe ".call" do
    it "wraps HTML fragments in a hardened standards-mode document with prelude script first", :aggregate_failures do
      wrapped = described_class.call(
        "<div id='demo'>Hello</div><script>window.demo = 1;</script>",
        blocked_hosts: ["dev.to"],
        local_http: false,
      )

      expect(wrapped).to start_with("<!DOCTYPE html>")
      expect(wrapped).to include('<html data-forem-embed="1" data-forem-theme="light">')
      expect(wrapped).to include('<meta name="referrer" content="no-referrer" data-forem-wrapper-meta="1">')
      expect(wrapped).to include('<meta http-equiv="Content-Security-Policy"')
      expect(wrapped).to include("frame-src 'none'")
      expect(wrapped).to include("worker-src 'none'")
      expect(wrapped).to include("form-action 'none'")
      expect(wrapped).to include('data-forem-wrapper-style="1"')
      expect(wrapped).to include('data-forem-wrapper-script="1"')
      expect(wrapped).to include('<div id="demo">Hello</div>')
      expect(wrapped).to include("<script>window.demo = 1;</script>")

      csp_idx = wrapped.index('http-equiv="Content-Security-Policy"')
      wrapper_idx = wrapped.index("data-forem-wrapper-script")
      user_script_idx = wrapped.index("window.demo = 1")
      expect(csp_idx).to be < wrapper_idx
      expect(wrapper_idx).to be < user_script_idx
    end

    it "preserves full document structure and head assets after wrapper controls", :aggregate_failures do
      input = <<~HTML
        <!DOCTYPE html>
        <html lang="fr">
          <head>
            <title>Widget</title>
            <style>body > p { color: navy; }</style>
          </head>
          <body class="custom-body" data-widget="yes">
            <p>Content &amp; details</p>
            <script>const ok = 1 < 2 && true;</script>
          </body>
        </html>
      HTML

      wrapped = described_class.call(input, blocked_hosts: ["dev.to"], local_http: false)

      expect(wrapped.scan("<!DOCTYPE html>").size).to eq(1)
      expect(wrapped).to include('lang="fr"')
      expect(wrapped).to include('class="custom-body"')
      expect(wrapped).to include('data-widget="yes"')
      expect(wrapped).to include("<title>Widget</title>")
      expect(wrapped).to include("<style>body > p { color: navy; }</style>")
      expect(wrapped).to include("const ok = 1 < 2 && true;")

      expect(wrapped.index("data-forem-wrapper-script")).to be < wrapped.index("<title>Widget</title>")
    end

    it "strips dangerous elements, meta overrides, prefetch links, autofocus, ping, autoplay, and unsafe URIs",
       :aggregate_failures do
      input = <<~HTML
        <base href="https://evil.test/">
        <meta http-equiv="refresh" content="0;url=https://evil.test/">
        <meta http-equiv="Content-Security-Policy" content="script-src *">
        <meta name="referrer" content="unsafe-url">
        <link rel="dns-prefetch" href="https://tracker.test">
        <link rel="stylesheet" href="https://cdn.example.test/style.css">
        <iframe srcdoc="<script>alert(1)</script>"></iframe>
        <object data="https://evil.test/x.swf"></object>
        <embed src="https://evil.test/x.swf">
        <a id="safe-link" href="https://example.com" target="_top" ping="https://track.test">Safe</a>
        <a id="js-link" href="javascript:alert(1)">JS</a>
        <a id="anchor-link" href="#section-2">Jump</a>
        <form action="javascript:alert(1)" target="_top">
          <input autofocus>
          <button formaction="https://evil.test">Submit</button>
        </form>
        <img src="https://cdn.example.test/pic.png">
        <audio autoplay src="https://cdn.example.test/sound.mp3"></audio>
      HTML

      wrapped = described_class.call(input, blocked_hosts: ["dev.to"], local_http: false)
      doc = Nokogiri::HTML5.parse(wrapped)

      expect(doc.css("base, iframe, object, embed")).to be_empty
      expect(doc.css('meta[http-equiv="refresh"]')).to be_empty
      expect(doc.css('meta[name="referrer"]').pluck("content")).to eq(["no-referrer"])
      expect(doc.css('link[rel="dns-prefetch"]')).to be_empty
      expect(doc.css('link[rel="stylesheet"]')).not_to be_empty

      safe_link = doc.at_css("#safe-link")
      expect(safe_link["href"]).to eq("https://example.com")
      expect(safe_link["target"]).to eq("_blank")
      expect(safe_link["rel"].split).to include("noopener", "noreferrer")
      expect(safe_link["ping"]).to be_nil

      expect(doc.at_css("#js-link")["href"]).to be_nil
      expect(doc.at_css("#anchor-link")["href"]).to eq("#section-2")
      expect(doc.at_css("#anchor-link")["target"]).to be_nil

      form = doc.at_css("form")
      expect(form["action"]).to be_nil
      expect(form["target"]).to be_nil
      expect(doc.at_css("input")["autofocus"]).to be_nil
      expect(doc.at_css("button")["formaction"]).to be_nil

      img = doc.at_css("img")
      expect(img["loading"]).to eq("lazy")
      expect(img["decoding"]).to eq("async")
      expect(doc.at_css("audio")["autoplay"]).to be_nil
    end

    it "escapes </script sequences inside serialized config JSON" do
      wrapped = described_class.call(
        "<p>Hi</p>",
        blocked_hosts: ["dev.to</script><script>alert(1)</script>"],
        local_http: false,
      )

      doc = Nokogiri::HTML5.parse(wrapped)
      wrapper_scripts = doc.css('script[data-forem-wrapper-script="1"]')
      expect(wrapper_scripts.size).to eq(1)
      expect(doc.css("script").size).to eq(1)
    end

    it "renders a safe fallback notice instead of crashing on overly complex HTML", :aggregate_failures do
      deep_html = "#{'<div>' * 300}deep#{'</div>' * 300}"
      wrapped = described_class.call(deep_html, blocked_hosts: ["dev.to"], local_http: false)

      expect(wrapped).to include(I18n.t("services.pages.embed_html_wrapper.complexity_fallback"))
      expect(wrapped).to include('<html lang="en" data-forem-embed="1"')
      expect(described_class.validate_complexity(deep_html)).to eq(:too_deep)

      stub_const("Pages::EmbedHtmlWrapper::MAX_DOM_NODES", 5)
      many_nodes = "<div><span>1</span><span>2</span><span>3</span><span>4</span><span>5</span><span>6</span></div>"
      expect(described_class.validate_complexity(many_nodes)).to eq(:too_many_nodes)
      expect(described_class.call(many_nodes)).to include(
        I18n.t("services.pages.embed_html_wrapper.complexity_fallback"),
      )
    end

    it "serves the complexity notice when the guard asset is missing", :aggregate_failures do
      allow(described_class).to receive(:inner_guard_source).and_raise(Errno::ENOENT)
      deep_html = "#{'<div>' * 300}deep#{'</div>' * 300}"

      expect(described_class.call(deep_html, blocked_hosts: [], local_http: false))
        .to include(I18n.t("services.pages.embed_html_wrapper.complexity_fallback"))
      expect { described_class.call("<p>Valid</p>", blocked_hosts: [], local_http: false) }
        .to raise_error(Errno::ENOENT)
    end

    it "serves the complexity notice when the guard config cannot be serialized", :aggregate_failures do
      options = { blocked_hosts: ["\xE9".b], local_http: false }
      deep_html = "#{'<div>' * 300}deep#{'</div>' * 300}"

      expect(described_class.call(deep_html, **options))
        .to include(I18n.t("services.pages.embed_html_wrapper.complexity_fallback"))
      expect { described_class.call("<p>Valid</p>", **options) }.to raise_error(JSON::GeneratorError)
    end

    it "propagates unrelated ArgumentError exceptions from tree sanitization" do
      wrapper = described_class.new("<p>Hello</p>", blocked_hosts: [], local_http: false)
      allow(wrapper).to receive(:sanitize_tree!).and_raise(ArgumentError, "unexpected bug")

      expect { wrapper.call }.to raise_error(ArgumentError, "unexpected bug")
    end

    it "sanitizes out-of-domain HTML5 inputs via the Nokogiri fallback path", :aggregate_failures do
      input = <<~HTML
        <table><tr><td>
          <a id="ent-js" href="&#106;avascript:alert(1)">Entity JS</a>
          <a id="tbl-link" href="https://example.com" ping="https://track.test">Table Link</a>
          <iframe src="https://evil.test/"></iframe>
          <img src="https://cdn.example.test/t.png">
        </td></tr></table>
      HTML

      wrapped = described_class.call(input, blocked_hosts: ["dev.to"], local_http: false)
      doc = Nokogiri::HTML5.parse(wrapped)

      expect(wrapped.index('http-equiv="Content-Security-Policy"')).to be < wrapped.index("<table")
      expect(doc.css("iframe")).to be_empty
      expect(doc.at_css("#ent-js")["href"]).to be_nil
      expect(doc.at_css("#tbl-link")["target"]).to eq("_blank")
      expect(doc.at_css("#tbl-link")["ping"]).to be_nil
      expect(doc.at_css("img")["loading"]).to eq("lazy")
      expect(doc.at_css("img")["decoding"]).to eq("async")
    end

    it "defers ambiguous HTML5 constructs to Nokogiri for parity", :aggregate_failures do
      abrupt_comment = '<div><!--><img src="https://cdn.example.test/c.png"><!-- --></div>'
      comment_doc = Nokogiri::HTML5.parse(described_class.call(abrupt_comment, blocked_hosts: [], local_http: false))
      expect(comment_doc.at_css("img")["loading"]).to eq("lazy")
      expect(comment_doc.at_css("img")["decoding"]).to eq("async")

      ignored_frame = "<div><frame><p>Keep</p></frame></div>"
      expect(described_class.call(ignored_frame, blocked_hosts: [], local_http: false)).to include("<p>Keep</p>")

      noncanonical_rcdata = "<textarea>Draft</textarea/><p>Keep</p></textarea>"
      rcdata_wrapped = described_class.call(noncanonical_rcdata, blocked_hosts: [], local_http: false)
      rcdata_doc = Nokogiri::HTML5.parse(rcdata_wrapped)
      expect(rcdata_doc.at_css("p")&.text).to eq("Keep")

      unclosed_list = "<ul>#{'<li>item' * 255}</ul>"
      expect(described_class.validate_complexity(unclosed_list)).to eq(:ok)

      nested_headings = "#{'<h1>' * 255}x#{'</h1>' * 255}"
      expect(described_class.validate_complexity(nested_headings)).to eq(:ok)

      nested_buttons = "#{'<button>' * 255}x#{'</button>' * 255}"
      expect(described_class.validate_complexity(nested_buttons)).to eq(:ok)

      body_in_head = described_class.call("<head><div>hi</div></head>", blocked_hosts: [], local_http: false)
      body_in_head_doc = Nokogiri::HTML5.parse(body_in_head)
      expect(body_in_head_doc.at_css("body div")&.text).to eq("hi")
      expect(body_in_head_doc.at_css("head div")).to be_nil

      head_after_body = described_class.call('<p>a</p><head><img src="https://cdn.example.test/x.png"></head>',
                                             blocked_hosts: [], local_http: false)
      expect(head_after_body.index("<p>a</p>")).to be < head_after_body.index("<img ")

      legacy_image_tag = '<p><image src="https://cdn.example.test/x.png"></image></p>'
      legacy_image_doc = Nokogiri::HTML5.parse(described_class.call(legacy_image_tag, blocked_hosts: [],
                                                                                      local_http: false))
      expect(legacy_image_doc.at_css("img")["loading"]).to eq("lazy")
      expect(legacy_image_doc.at_css("img")["decoding"]).to eq("async")

      style_after_head = described_class.call("<head></head><style>p{color:red}</style><p>x</p>",
                                              blocked_hosts: [], local_http: false)
      style_after_head_doc = Nokogiri::HTML5.parse(style_after_head)
      expect(style_after_head_doc.css("head style").map(&:text)).to include("p{color:red}")
      expect(style_after_head_doc.at_css("body style")).to be_nil

      leading_ws_doc = Nokogiri::HTML5.parse(described_class.call("  hello", blocked_hosts: [], local_http: false))
      expect(leading_ws_doc.at_css("body").inner_html).to eq("hello")

      attrs_401 = (0...401).map { |i| "data-a#{i}=\"1\"" }.join(" ")
      wide_tag = "<div #{attrs_401}>wide</div>"
      expect(described_class.validate_complexity(wide_tag)).to eq(:too_deep)
      expect(described_class.call(wide_tag, blocked_hosts: [], local_http: false)).to include(
        I18n.t("services.pages.embed_html_wrapper.complexity_fallback"),
      )
    end

    it "snapshots the input string at initialization so later caller mutations do not alter output" do
      mutable_html = +"<p>Original</p>"
      wrapper = described_class.new(mutable_html, blocked_hosts: [], local_http: false)
      mutable_html.replace("<p>Mutated</p>")

      rendered = wrapper.call
      expect(rendered).to include("<p>Original</p>")
      expect(rendered).not_to include("<p>Mutated</p>")
    end

    it "enforces an inline and first-party-only CSP with zero external scripts, styles, or network egress",
       :aggregate_failures do
      allow(Settings::General).to receive(:app_domain).and_return("dev.to")
      allow(Subforem).to receive(:cached_all_domains).and_return(["dev.to", "sub.dev.to"])
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return("media2.dev.to")
      allow(ApplicationConfig).to receive(:[]).with("PRIOR_CLOUDFLARE_IMAGES_DOMAIN").and_return("media.dev.to")
      allow(ApplicationConfig).to receive(:[]).with("CARRIERWAVE_ASSET_HOST")
        .and_return("https://dev-to-uploads.s3.amazonaws.com")
      allow(ApplicationConfig).to receive(:[]).with("AWS_BUCKET_NAME").and_return("dev-to-uploads")
      allow(ApplicationConfig).to receive(:[]).with("AWS_UPLOAD_REGION").and_return("us-east-1")
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_CDN_URL").and_return("https://assets.dev.to")

      csp = described_class.meta_csp_content(local_http: false)
      http_csp = described_class.http_csp_header(frame_ancestors: "https://dev.to", local_http: false)

      expect(described_class::SANDBOX_DIRECTIVE.split).not_to include("allow-forms")
      expect(csp).to include("default-src 'none'")
      expect(csp).to include("script-src 'unsafe-inline';")
      expect(csp).to include("style-src 'unsafe-inline' data: blob:;")
      expect(csp).to include("connect-src 'none'")
      expect(csp).to include("https://dev.to/uploads/")
      expect(csp).to include("https://dev.to/assets/")
      expect(csp).to include("https://dev-to-uploads.s3.amazonaws.com/uploads/")
      expect(csp).to include("https://assets.dev.to/assets/")
      expect(csp).not_to include("https: ")
      expect(csp).not_to include("https:;")
      expect(csp).not_to include("wss:")
      expect(csp).not_to include("media2.dev.to")
      expect(csp).not_to include("media.dev.to")
      expect(http_csp).to include("upgrade-insecure-requests")

      wrapped = described_class.call("<p>Locked</p>", blocked_hosts: ["dev.to"], local_http: false)
      expect(wrapped).to include('"allowExternalNetwork":false')
      expect(wrapped).to include('"lockdown":true')
    end

    it "never permits Cloudflare image proxy hosts even if misconfigured as an asset host" do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("CLOUDFLARE_IMAGES_DOMAIN").and_return("media2.dev.to")
      allow(ApplicationConfig).to receive(:[]).with("CARRIERWAVE_ASSET_HOST").and_return("https://media2.dev.to")
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_CDN_URL").and_return("https://media2.dev.to")

      csp = described_class.meta_csp_content(local_http: false)
      expect(csp).not_to include("media2.dev.to")
    end

    it "sanitizes SVG xlink:href links to strip dangerous schemes and enforce target and rel", :aggregate_failures do
      input = <<~HTML
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
          <a id="svg-bad" xlink:href="javascript:alert(1)"><text>Bad</text></a>
          <a id="svg-good" xlink:href="https://example.com/ok"><text>Good</text></a>
        </svg>
      HTML

      wrapped = described_class.call(input, blocked_hosts: ["dev.to"], local_http: false)
      doc = Nokogiri::HTML5.parse(wrapped)

      bad_link = doc.at_css("#svg-bad")
      expect(bad_link.attribute_nodes.map(&:name)).not_to include("href")

      good_link = doc.at_css("#svg-good")
      expect(good_link["target"]).to eq("_blank")
      expect(good_link["rel"].split).to include("noopener", "noreferrer")
    end
  end

  describe ".preview_result" do
    it "returns wrapped HTML within byte limit and 422 when oversized", :aggregate_failures do
      ok = described_class.preview_result("<p>Preview</p>")
      expect(ok[:status]).to eq(:ok)
      expect(ok[:json][:wrapped_html]).to include('data-forem-embed="1"')

      too_big = described_class.preview_result("a" * (Page::MAX_EMBED_HTML_BYTES + 1))
      expect(too_big[:status]).to eq(:unprocessable_entity)
      expect(too_big[:json][:error]).to be_present
    end
  end
end
