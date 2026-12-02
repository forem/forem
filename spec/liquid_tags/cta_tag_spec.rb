require "rails_helper"

RSpec.describe CtaTag, type: :liquid_tag do
  describe "#render" do
    let(:link) { "https://dev.to/" }
    let(:description) { "DEV Community" }

    def generate_details_liquid(options, description)
      Liquid::Template.register_tag("cta", described_class)
      Liquid::Template.parse("{% cta #{options} %} #{description} {% endcta %}")
    end

    it "contains the correct static attributes" do
      rendered = generate_details_liquid(link, description).render

      expect(rendered).to include("class=\"crayons-btn crayons-btn--primary")
      expect(rendered).to include("role=\"button")
    end

    it "generates the correct href attribute" do
      rendered = generate_details_liquid(link, description).render
      expect(rendered).to include("href=\"#{link}")
    end

    it "contains the correct description" do
      rendered = generate_details_liquid(link, description).render
      expect(rendered).to include(description)
    end

    it "limits the description to 128 characters" do
      long_description = "We do not allow for more than hundred and twenty eight characters in the description of " \
                         "the CTA. This is the same as what we allow for article titles."
      rendered = generate_details_liquid(link, long_description).render
      expect(rendered).to include("We do not allow for more than hundred and twenty eight characters in the " \
                                  "description of the CTA. This is the same as what we ...")
      expect(rendered).not_to include("article titles.")
    end

    it "strips all tags from the description" do
      rendered = generate_details_liquid(link, "<div class='crayons'>DEV Community</div>").render
      expect(rendered).to include("DEV Community")
      expect(rendered).not_to include("class='crayons'")
      expect(rendered).not_to include("<div")
      expect(rendered).not_to include("</div>")
    end

    it "does not double-escape HTML entities in the description" do
      rendered = generate_details_liquid(link, "Read &amp; subscribe").render
      expect(rendered).to include(">Read &amp; subscribe</a>")
      expect(rendered).not_to include("&amp;amp;")
    end

    it "renders raw ampersands and quotes in the description without double-escaping" do
      rendered = generate_details_liquid(link, 'Build & ship "fast"').render
      expect(rendered).to include(">Build &amp; ship &quot;fast&quot;</a>")
      expect(rendered).not_to include("&amp;amp;")
    end

    it "keeps entity-encoded HTML tags escaped in the description" do
      rendered = generate_details_liquid(link, "&lt;script&gt;alert(1)&lt;/script&gt;Click here").render
      expect(rendered).to include("&lt;script&gt;alert(1)&lt;/script&gt;Click here")
      expect(rendered).not_to include("<script>")
      expect(rendered).not_to include("&amp;lt;")
    end

    it "truncates based on decoded character length without splitting entities" do
      long_description = "#{'a' * 124} &amp; more"
      rendered = generate_details_liquid(link, long_description).render
      expect(rendered).to include(">#{'a' * 124} ...</a>")
      expect(rendered).not_to include("&amp;...")
    end

    it "uses the decoded length to decide whether to truncate" do
      # Encoded length is 131 (> 128) but decoded length is 127, so nothing should be truncated.
      description_with_entity = "#{'a' * 120} &amp; tail"
      rendered = generate_details_liquid(link, description_with_entity).render
      expect(rendered).to include(">#{'a' * 120} &amp; tail</a>")
      expect(rendered).not_to include("...")
    end

    it "unescapes HTML entities in valid links" do
      rendered = generate_details_liquid("https://dev.to/search?q=a&amp;sort=latest", description).render
      expect(rendered).to include('href="https://dev.to/search?q=a&amp;sort=latest"')
      expect(rendered).not_to include("&amp;amp;")
    end

    describe "URL validation" do
      it "rejects javascript: URLs" do
        expect do
          generate_details_liquid("javascript:alert(1)", description)
        end.to raise_error(StandardError, /Invalid URL for 'link'/)
      end

      it "rejects HTML-entity-encoded javascript: URLs" do
        expect do
          generate_details_liquid("javascript&#58;alert(1)", description)
        end.to raise_error(StandardError, /Invalid URL for 'link'/)

        expect do
          generate_details_liquid("&#106;avascript:alert(1)", description)
        end.to raise_error(StandardError, /Invalid URL for 'link'/)
      end

      it "rejects data: and vbscript: URLs" do
        expect do
          generate_details_liquid("data:text/html,<script>alert(1)</script>", description)
        end.to raise_error(StandardError, /Invalid URL for 'link'/)

        expect do
          generate_details_liquid("vbscript:msgbox(1)", description)
        end.to raise_error(StandardError, /Invalid URL for 'link'/)
      end

      it "rejects blank or hostless URLs" do
        expect do
          generate_details_liquid("", description)
        end.to raise_error(StandardError, /Invalid URL for 'link'/)

        expect do
          generate_details_liquid("https:javascript:alert(1)", description)
        end.to raise_error(StandardError, /Invalid URL for 'link'/)
      end
    end
  end
end
