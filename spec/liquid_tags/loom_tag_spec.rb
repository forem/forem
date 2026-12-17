require "rails_helper"

RSpec.describe LoomTag, type: :liquid_tag do
  subject(:loom_tag) { described_class }

  let(:article) { create(:article) }
  let(:user) { create(:user) }
  let(:parse_context) { { source: article, user: user } }
  let(:loom_share_url) { "https://loom.com/share/12fb674d39dd4fe281becee7cdbc3cd1" }
  let(:loom_embed_url) { "https://loom.com/embed/12fb674d39dd4fe281becee7cdbc3cd1" }
  let(:www_loom_url) { "https://www.loom.com/share/12fb674d39dd4fe281becee7cdbc3cd1" }
  let(:loom_url_with_query) do
    "https://loom.com/share/12fb674d39dd4fe281becee7cdbc3cd1?sharedAppSource=personal_library"
  end
  let(:loom_url_with_timestamp) do
    "https://www.loom.com/share/12fb674d39dd4fe281becee7cdbc3cd1?t=45&sid=0a1b2c3d-4e5f-6789-abcd-ef0123456789"
  end
  let(:expected_link) { "https://loom.com/embed/12fb674d39dd4fe281becee7cdbc3cd1" }

  let(:invalid_loom_urls) do
    [
      "https://loom.com/embed/should_have_no_underscores",
      "https://loom.com/embed/should-have-no-dashes",
    ]
  end

  let(:registry_regexp) do
    %r{https://(?:www\.)?loom\.com/(?:share|embed)/(?<video_id>[a-zA-Z0-9]+)(?:\?[\w=-]+)?$}
  end

  def generate_embed(url)
    UnifiedEmbed.register(described_class, regexp: registry_regexp)
    Liquid::Template.parse("{% embed #{url} %}")
  end

  describe "rendering" do
    it "returns StandardError for invalid Loom URL", :aggregate_failures do
      invalid_loom_urls.each do |invalid_url|
        stub_network_request(url: invalid_url, status_code: 404)
        expect do
          generate_embed(invalid_url)
        end.to raise_error(StandardError, "URL provided was not found; please check and try again")
      end
    end

    it "returns Loom embed for valid Loom share URL" do
      stub_network_request(url: loom_share_url)
      embed = generate_embed(loom_share_url).render

      expect(embed).to include("<iframe")
      expect(embed).to include("src=\"#{expected_link}\"")
    end

    it "returns Loom embed for valid Loom embed URL" do
      stub_network_request(url: loom_embed_url)
      embed = generate_embed(loom_embed_url).render

      expect(embed).to include("<iframe")
      expect(embed).to include("src=\"#{expected_link}\"")
    end

    it "returns Loom embed for valid Loom www URL" do
      stub_network_request(url: www_loom_url)
      embed = generate_embed(www_loom_url).render

      expect(embed).to include("<iframe")
      expect(embed).to include("src=\"#{expected_link}\"")
    end

    it "returns Loom embed for a share URL with several query parameters" do
      stub_network_request(url: loom_url_with_timestamp)
      embed = generate_embed(loom_url_with_timestamp).render

      expect(embed).to include("<iframe")
      expect(embed).to include("src=\"#{expected_link}\"")
    end

    it "returns Loom embed for valid Loom URL with query paramaters" do
      stub_network_request(url: loom_url_with_query)
      embed = generate_embed(loom_url_with_query).render

      expect(embed).to include("<iframe")
      expect(embed).to include("src=\"#{expected_link}\"")
    end
  end
end
