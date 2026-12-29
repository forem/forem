require "rails_helper"

RSpec.describe CrayonsHelper do
  describe "#crayons_icon_tag" do
    let(:icon_tag) { helper.crayons_icon_tag("twitter.svg") }

    it "generates an SVG tag" do
      expect(icon_tag).to match(%r{\A<svg.*</svg>\n\z}m)
    end

    it "includes the correct class" do
      expect(icon_tag).to match(/class="crayons-icon"/)
    end

    it "allows disabling color inheritance via the native attribute" do
      icon_tag = helper.crayons_icon_tag(:twitter, native: true)
      expect(icon_tag).to match(/class="crayons-icon crayons-icon--default"/)
    end

    it "adds the correct ARIA role" do
      expect(icon_tag).to match(/role="img"/)
    end

    it "works when the .svg suffix is omitted" do
      expect(helper.crayons_icon_tag("twitter")).to eq(icon_tag)
    end

    it "accepts a symbol for the name parameter" do
      expect(helper.crayons_icon_tag(:twitter)).to eq(icon_tag)
    end

    it "allows specifying additional CSS classes" do
      icon_tag = helper.crayons_icon_tag("twitter", class: "pointer-events-none")
      expect(icon_tag).to match(/class="crayons-icon pointer-events-none"/)
    end

    it "passes additional keyword arguments to the wrapped tag" do
      icon_tag = helper.crayons_icon_tag("twitter", title: "Test")
      expect(icon_tag).to match(%r{<title.*>Test</title>})
    end

    it "allows mixing extra classes and the native option" do
      icon_tag = helper.crayons_icon_tag(:twitter, class: "test", native: true)
      expect(icon_tag).to match(/class="crayons-icon crayons-icon--default test"/)
    end

    it "renders the copy icon with its own ID and title on the native path" do
      allow(InlineSvg::IdGenerator::Randomness).to receive(:call).and_return("fixed")
      options = { id: "article-copy-icon", title: "Copy & share", aria_hidden: true }
      expected = helper.inline_svg_tag(
        "copy.svg", aria: true, class: "crayons-icon mx-2 shrink-0", width: 24, height: 24, **options
      )
      allow(helper).to receive(:inline_svg_tag).and_call_original

      expect(helper.crayons_icon_tag(:copy, class: "mx-2 shrink-0", **options)).to eq(expected)
      expect(helper.crayons_icon_tag(:copy)).not_to include("article-copy-icon")
      expect(helper).not_to have_received(:inline_svg_tag)
    end

    it "preserves InlineSvg's escaping and replacement of existing IDs" do
      [["copy", 'a"&b'], ["algolia", "replacement"]].each do |name, id|
        expected = helper.inline_svg_tag(
          "#{name}.svg", aria: true, class: "crayons-icon", width: 24, height: 24, id: id
        )
        expect(helper.crayons_icon_tag(name, id: id)).to eq(expected)
      end
    end

    it "loads SVGs from the boot-time CachedAssetFile without reading from disk per render" do
      expect(InlineSvg.configuration.asset_file).to be_a(InlineSvg::CachedAssetFile)
      allow(File).to receive(:read).and_call_original

      helper.crayons_icon_tag("twitter")

      expect(File).not_to have_received(:read)
    end

    it "renders icons with an embedded title on the native path identically to inline_svg_tag" do
      allow(InlineSvg::IdGenerator::Randomness).to receive(:call).and_return("fixed")
      opts = { aria_hidden: true, width: 24, height: 24, id: "mlh-btn" }
      expected = helper.inline_svg_tag("mlh-icon.svg", aria: true, class: "crayons-icon crayons-icon--default", **opts)
      allow(helper).to receive(:inline_svg_tag).and_call_original

      expect(helper.crayons_icon_tag("mlh-icon", class: "crayons-icon--default", **opts)).to eq(expected)
      expect(helper).not_to have_received(:inline_svg_tag)

      override = helper.inline_svg_tag("mlh-icon.svg", aria: true, class: "crayons-icon", width: 24, height: 24,
                                                       title: "MLH")
      expect(helper.crayons_icon_tag("mlh-icon", title: "MLH")).to eq(override)
    end

    it "preserves sequential title IDs when an embedded-title icon falls back" do
      allow(InlineSvg::IdGenerator::Randomness).to receive(:call).and_return("seq-1", "seq-2", "seq-3")
      base = { aria: true, class: "crayons-icon", height: 24 }
      expected = [24.5, 24].map { |width| helper.inline_svg_tag("mlh-icon.svg", width: width, **base) }
      allow(InlineSvg::IdGenerator::Randomness).to receive(:call).and_return("seq-1", "seq-2", "seq-3")
      expect([helper.crayons_icon_tag("mlh-icon", width: 24.5), helper.crayons_icon_tag("mlh-icon")]).to eq(expected)
    end
  end

  describe "checked gem icons" do
    def svg_paths(markup)
      Nokogiri::HTML.fragment(markup).css("path").map do |path|
        path.attributes.transform_values(&:value)
      end
    end

    # The gem is drawn in currentColor, which the themes set to a yellow
    # (--reaction-favorite-color), so a white checkmark is hard to see on it.
    %w[favorite-checked small-favorite-checked].each do |icon_name|
      it "draws the checkmark of #{icon_name} in black" do
        paths = svg_paths(helper.crayons_icon_tag(icon_name, native: true))
        checkmark = paths.detect { |attributes| attributes["fill"] == "none" }

        expect(checkmark).to include("stroke" => "#000")
      end
    end

    it "keeps the copy inlined in buildArticleHTML.js identical to small-favorite-checked.svg" do
      asset = Rails.root.join("app/assets/images/small-favorite-checked.svg").read
      script = Rails.root.join("app/assets/javascripts/utilities/buildArticleHTML.js").read
      inlined_svg = script[%r{data-favorited-icon="self".*?(<svg.*?</svg>)}m, 1]

      expect(inlined_svg).to be_present
      expect(svg_paths(inlined_svg)).to eq(svg_paths(asset))
    end
  end
end
