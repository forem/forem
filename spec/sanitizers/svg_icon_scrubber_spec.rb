require "rails_helper"

RSpec.describe SvgIconScrubber do
  describe ".sanitize" do
    it "returns empty string for blank inputs" do
      expect(described_class.sanitize(nil)).to eq("")
      expect(described_class.sanitize("")).to eq("")
      expect(described_class.sanitize("   \n\t  ")).to eq("")
    end

    it "preserves allowed SVG elements, camelCase adjustments, and local fragment URLs" do
      svg = <<~SVG
        <svg xmlns="http://www.w3.org/2000/svg" viewbox="0 0 24 24" width="24" height="24">
          <defs>
            <clippath id="clip0"><rect width="24" height="24"/></clippath>
            <lineargradient id="g0" gradientunits="userSpaceOnUse"><stop offset="0" stop-color="#000"/></lineargradient>
          </defs>
          <!-- stripped comment -->
          <g clip-path="url('#clip0')"><path d="M0 0h24v24H0z" fill="url(#g0)"/></g>
        </svg>
      SVG

      result = described_class.sanitize(svg)
      expect(result).to include('viewBox="0 0 24 24"')
      expect(result).to include("<clipPath id=\"clip0\"><rect width=\"24\" height=\"24\"></rect></clipPath>")
      expect(result).to include("<linearGradient id=\"g0\" gradientUnits=\"userSpaceOnUse\">")
      expect(result).to include("clip-path=\"url('#clip0')\"")
      expect(result).to include('fill="url(#g0)"')
      expect(result).not_to include("stripped comment")
    end

    it "strips disallowed elements, event handlers, and unsafe attribute values", :aggregate_failures do
      svg = <<~SVG
        text before
        <svg viewBox="0 0 24 24" onload="alert(1)" xmlns="http://evil.example/svg">
          <script>alert(1)</script>
          <path d="M0 0" fill="url(https://evil.example/x)" stroke="javascript:alert(1)" data-action="click->x#y"/>
        </svg>
      SVG

      result = described_class.sanitize(svg)
      expect(result).to start_with("<svg ")
      expect(result).to include('viewBox="0 0 24 24"')
      expect(result).to include('<path d="M0 0"></path>')
      expect(result).not_to include("text before")
      expect(result).not_to include("onload")
      expect(result).not_to include("evil.example")
      expect(result).not_to include("<script")
      expect(result).not_to include("javascript:")
      expect(result).not_to include("data-action")
    end
  end

  describe ".valid_svg?" do
    it "accepts well-formed vector icons including unknown non-event attributes" do
      expect(described_class.valid_svg?("<svg xmlns='http://www.w3.org/2000/svg'><path d='M0 0'/></svg>")).to be(true)
      expect(described_class.valid_svg?("<svg foo='bar'></svg>")).to be(true)
      expect(described_class.valid_svg?("<svg foo='bar'>")).to be(true)
    end

    it "rejects blank, multi-root, text-wrapped, disallowed-tag, and unsafe-attribute SVGs" do
      [
        nil,
        "",
        "   ",
        "text <svg></svg>",
        "<svg></svg><svg></svg>",
        "<svg onload='1'></svg>",
        "<svg><script>1</script></svg>",
        "<svg><foreignObject><div>x</div></foreignObject></svg>",
        "<svg><a xlink:href='javascript:void(0)'></a></svg>",
        "<svg xml:base='https://example.com/'></svg>",
        "<svg data-controller='x'></svg>",
        "<svg fill='java&#x09;script:alert(1)'></svg>",
        "<svg><path fill='url(https://example.com/p)' d='M0 0'/></svg>",
      ].each do |invalid_svg|
        expect(described_class.valid_svg?(invalid_svg)).to be(false), "expected invalid: #{invalid_svg.inspect}"
      end
    end
  end
end
