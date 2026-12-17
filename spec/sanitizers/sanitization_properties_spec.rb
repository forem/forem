require "rails_helper"

RSpec.describe "Sanitization property invariants" do # rubocop:disable RSpec/DescribeClass
  let(:svg_tags) do
    %w[svg g path circle rect script iframe foreignObject image a style animate set desc title]
  end
  let(:svg_attrs) do
    [
      'viewBox="0 0 24 24"',
      'd="M0 0h24v24H0z"',
      'fill="currentColor"',
      'fill="url(#grad1)"',
      'fill="url(javascript:alert(1))"',
      'onload="alert(1)"',
      'onerror="alert(1)"',
      'onclick="alert(1)"',
      'href="javascript:alert(1)"',
      'xlink:href="javascript:alert(1)"',
      'style="background:url(javascript:alert(1))"',
      'data-action="click->foo#bar"',
      'class="icon"',
    ]
  end
  let(:html_tags) do
    %w[p a img div span code pre td th table script iframe style svg details summary]
  end
  let(:html_attrs) do
    [
      'href="https://dev.to"',
      'href="javascript:alert(1)"',
      'href="&#x6a;avascript:alert(1)"',
      'href="vbscript:msgbox(1)"',
      'href="  JaVaScRiPt:alert(1)"',
      'src="https://example.com/a.png"',
      'src="data:text/html,<script>alert(1)</script>"',
      'onerror="alert(1)"',
      'onload="alert(1)"',
      'style="text-align: center"',
      'style="color: red; text-align: right; background: url(javascript:alert(1))"',
      'class="highlight"',
      'title="{% raw %}hello{% endraw %}"',
      'alt="test {% liquid %}"',
    ]
  end

  def generate_svg(rng, tags, attrs)
    inner = Array.new(rng.rand(1..4)) do
      tag = tags.sample(random: rng)
      chosen_attrs = Array.new(rng.rand(0..3)) { attrs.sample(random: rng) }.join(" ")
      "<#{tag} #{chosen_attrs}>#{rng.rand(2).zero? ? 'text' : ''}</#{tag}>"
    end.join
    prefix = rng.rand(3).zero? ? "<script>alert(1)</script>" : ""
    "#{prefix}<svg #{attrs.sample(random: rng)}>#{inner}</svg>"
  end

  def generate_html(rng, tags, attrs)
    Array.new(rng.rand(1..5)) do
      tag = tags.sample(random: rng)
      chosen_attrs = Array.new(rng.rand(0..3)) { attrs.sample(random: rng) }.join(" ")
      body = case rng.rand(4)
             when 0 then '<span class="k">x</span>'
             when 1 then "<svg><style><img src=x onerror=alert(1)></style></svg>"
             when 2 then "<math><mtext><table><mglyph><style><!--</style><img src=x onerror=alert(1)>"
             else "hello &amp; world"
             end
      "<#{tag} #{chosen_attrs}>#{body}</#{tag}>"
    end.join
  end

  describe SvgIconScrubber do
    it "is idempotent and strips all XSS vectors across 1,000 fuzzed SVG inputs" do
      rng = Random.new(424_242)

      1_000.times do |i|
        raw = generate_svg(rng, svg_tags, svg_attrs)
        once = described_class.sanitize(raw)
        twice = described_class.sanitize(once)

        expect(twice).to eq(once), "Non-idempotent at iteration #{i}:\nraw: #{raw}\nonce: #{once}\ntwice: #{twice}"
        expect(once).not_to match(/<(?:script|iframe|foreignobject)\b/i), "Disallowed tag survived at #{i}: #{once}"
        expect(once).not_to match(/<[^>]*\bon\w+\s*=/i), "Event handler survived at #{i}: #{once}"
        expect(once).not_to match(/(?:href|src|action|formaction)\s*=\s*["']\s*(?:javascript|vbscript|data)\s*:/i),
                            "Disallowed URI scheme survived at #{i}: #{once}"
        expect(once).not_to match(/\bxlink:href\s*=/i), "xlink:href survived at #{i}: #{once}"
        if once.present?
          expect(described_class.valid_svg?(once)).to be(true), "Sanitized SVG failed valid_svg? at #{i}: #{once}"
        end
      end
    end
  end

  describe RenderedMarkdownScrubber do
    let(:scrubber) { described_class.new }
    let(:sanitizer) { Rails::Html::SafeListSanitizer.new }

    it "is idempotent and strips XSS and Liquid attribute syntax across 1,000 fuzzed HTML inputs" do
      rng = Random.new(987_654)

      1_000.times do |i|
        raw = generate_html(rng, html_tags, html_attrs)
        once = sanitizer.sanitize(raw, scrubber: scrubber).to_s
        twice = sanitizer.sanitize(once, scrubber: scrubber).to_s
        thrice = sanitizer.sanitize(twice, scrubber: scrubber).to_s

        # Unwrapping <math>/<mglyph> inside <p> can expose <table> inside <p>, which HTML5
        # auto-closes on re-parse; output must converge by pass 2 and stay XSS-free on every pass.
        expect(thrice).to eq(twice), "Did not converge by pass 2 at iteration #{i}:\ntwice: #{twice}\nthrice: #{thrice}"
        [once, twice].each do |output|
          expect(output).not_to match(/<(?:script|iframe)\b/i), "Disallowed tag survived at #{i}: #{output}"
          expect(output).not_to match(/<[^>]*\bon\w+\s*=/i), "Event handler survived at #{i}: #{output}"
          expect(output).not_to match(/(?:href|src|action|formaction)\s*=\s*["']\s*(?:javascript|vbscript|data)\s*:/i),
                                "Disallowed URI scheme survived at #{i}: #{output}"
          expect(output).not_to match(/="[^"]*(?:\{%|%\})[^"]*"/),
                                "Liquid syntax survived in attribute at #{i}: #{output}"
        end
      end
    end
  end
end
