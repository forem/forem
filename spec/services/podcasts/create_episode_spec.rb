require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"
require "rss"
require "rss/itunes"

RSpec.describe Podcasts::CreateEpisode, type: :service do
  let_it_be(:podcast, refind: true) do
    RequestStore.clear!
    create(:podcast)
  end
  let_it_be(:developertea_rss_item) do
    RSS::Parser.parse("spec/support/fixtures/podcasts/developertea.rss", false).items.first
  end

  context "when item has an https media_url" do
    let(:item) { Podcasts::EpisodeRssItem.from_item(developertea_rss_item) }

    before do
      stub_request(:head, item.enclosure_url).to_return(status: 200)
    end

    it "creates an episode with expected data, processed_html, and availability statuses", :aggregate_failures do
      episode = nil
      expect do
        episode = described_class.call(podcast.id, item)
      end.to change(PodcastEpisode, :count).by(1)

      expect(episode.title).to eq("Individual Contributor Career Growth w/ Matt Klein (part 1)")
      expect(episode.podcast_id).to eq(podcast.id)
      expect(episode.website_url).to eq("http://developertea.simplecast.fm/50464d4b")
      expect(episode.guid).to include("53b17a1e-271b-40e3-a084-a67b4fcba562")
      expect(episode.processed_html).not_to be_blank
      expect(episode.https?).to be true
      expect(episode.reachable).to be true
    end

    it "rescues an exception when pubDate is invalid" do
      allow(item).to receive(:pubDate).and_return("not a date, haha")
      episode = described_class.call(podcast.id, item)
      expect(episode).to be_persisted
      expect(episode.published_at).to be_nil
    end

    it "rescues an exception when pubDate is nil" do
      allow(item).to receive(:pubDate).and_return(nil)
      episode = described_class.call(podcast.id, item)
      expect(episode).to be_persisted
      expect(episode.published_at).to be_nil
    end
  end

  context "when item has an http media url" do
    let_it_be(:rss_item) do
      RSS::Parser.parse("spec/support/fixtures/podcasts/awayfromthekeyboard.rss", false).items.first
    end
    let(:item) { Podcasts::EpisodeRssItem.from_item(rss_item) }
    let(:https_url) do
      "https://awayfromthekeyboard.com/wp-content/uploads/2018/02/Episode_075_Lara_Hogan_Demystifies_Public_Speaking.mp3"
    end

    it "sets media_url to https version when it is available" do
      stub_request(:head, https_url).to_return(status: 200)
      episode = described_class.call(podcast.id, item)
      expect(episode.media_url).to eq(https_url)
      expect(episode.https?).to be true
      expect(episode.reachable).to be true
    end

    it "keeps an http media url when https version is not available" do
      stub_request(:head, https_url).to_return(status: 404)
      stub_request(:head, item.enclosure_url).to_return(status: 200)
      episode = described_class.call(podcast.id, item)
      expect(episode.media_url).to eq(item.enclosure_url)
      expect(episode.https?).to be false
      expect(episode.reachable).to be true
    end
  end

  context "when item is not a podcast episode" do
    let_it_be(:rss_item) do
      RSS::Parser.parse("spec/support/fixtures/podcasts/codepunk.rss", false).items.first
    end
    let(:item) { Podcasts::EpisodeRssItem.from_item(rss_item) }

    it "does not raise an error or create an episode", :aggregate_failures do
      expect do
        expect { described_class.call(podcast.id, item) }.not_to raise_error
      end.not_to change(PodcastEpisode, :count)
    end
  end

  context "when attempting to create duplicate episodes" do
    let(:item) { Podcasts::EpisodeRssItem.from_item(developertea_rss_item) }
    let!(:episode) do
      create(:podcast_episode, podcast: podcast, title: "outdated title", media_url: item.enclosure_url)
    end

    before do
      stub_request(:head, item.enclosure_url).to_return(status: 200)
    end

    it "updates the existing episode and its columns", :aggregate_failures do
      new_episode = described_class.call(podcast.id, item)
      expect(new_episode.id).to eq(episode.id)
      expect(new_episode.title).to eq(item.title)
    end
  end

  context "when episodes contain non-latin script titles" do
    let(:rss_item) { RSS::Parser.parse("spec/support/fixtures/podcasts/design_takoy.rss", false).items.first }
    let(:item) { Podcasts::EpisodeRssItem.from_item(rss_item) }

    before do
      stub_request(:head, item.enclosure_url).to_return(status: 200)
    end

    it "transliterates title to build a slug" do
      episode = described_class.call(podcast.id, item)

      expect(episode.title).to start_with("Зачем режиссерам презентации и как их создают?")
      expect(episode.slug).to start_with("zachiem-riezhissieram-priezientatsii-i-kak-ikh-sozdaiut")
    end
  end

  context "when item has non-http(s) URLs" do
    let(:item) { Podcasts::EpisodeRssItem.from_item(developertea_rss_item) }

    it "ignores javascript: enclosure_url and does not create an episode" do
      allow(item).to receive(:enclosure_url).and_return("javascript:alert(1)")

      expect do
        expect(described_class.call(podcast.id, item)).to be_nil
      end.not_to change(PodcastEpisode, :count)
    end

    it "strips javascript: website_url from episode attributes" do
      stub_request(:head, item.enclosure_url).to_return(status: 200)
      allow(item).to receive(:link).and_return("javascript:alert(1)")

      episode = described_class.call(podcast.id, item)
      expect(episode.website_url).to be_nil
    end
  end
end
