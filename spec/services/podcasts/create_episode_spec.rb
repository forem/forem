require "rails_helper"
require "rss"
require "rss/itunes"

RSpec.describe Podcasts::CreateEpisode, type: :service do
  let!(:podcast) { create(:podcast) }

  context "when item has an https media_url" do
    let(:rss_item) { RSS::Parser.parse("spec/support/fixtures/podcasts/developertea.rss", false).items.first }
    let!(:item) { Podcasts::EpisodeRssItem.from_item(rss_item) }

    before do
      stub_request(:head, item.enclosure_url).to_return(status: 200)
    end

    it "creates an episode" do
      expect do
        described_class.call(podcast.id, item)
      end.to change(PodcastEpisode, :count).by(1)
    end

    it "creates an episode with correct data" do
      episode = described_class.call(podcast.id, item)
      expect(episode.title).to eq("Individual Contributor Career Growth w/ Matt Klein (part 1)")
      expect(episode.podcast_id).to eq(podcast.id)
      expect(episode.website_url).to eq("http://developertea.simplecast.fm/50464d4b")
      expect(episode.guid).to include("53b17a1e-271b-40e3-a084-a67b4fcba562")
    end

    it "preserves the publication time and offset from the RSS feed" do
      episode = described_class.call(podcast.id, item)

      expect(episode.published_at).to eq(Time.utc(2019, 6, 19, 9))
    end

    it "accepts a publication date without a time" do
      allow(item).to receive(:pubDate).and_return("2019-06-19")
      episode = described_class.call(podcast.id, item)

      expect(episode.published_at.to_date).to eq(Date.new(2019, 6, 19))
    end

    it "populates processed_html" do
      episode = described_class.call(podcast.id, item)
      expect(episode.processed_html).not_to be_blank
    end

    it "sets correct availability statuses" do
      episode = described_class.call(podcast.id, item)
      expect(episode.https?).to be true
      expect(episode.reachable).to be true
    end

    it "rescues an exception when pubDate is invalid" do
      allow(item).to receive(:pubDate).and_return("not a date, haha")
      episode = described_class.call(podcast.id, item)
      expect(episode).to be_persisted
      expect(episode.published_at).to be_nil
    end

    it "does not infer the publication date from a time-only value" do
      allow(item).to receive(:pubDate).and_return("08:00")
      episode = described_class.call(podcast.id, item)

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
    let(:rss_item) { RSS::Parser.parse("spec/support/fixtures/podcasts/awayfromthekeyboard.rss", false).items.first }
    let!(:item) { Podcasts::EpisodeRssItem.from_item(rss_item) }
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
    let(:items) { RSS::Parser.parse("spec/support/fixtures/podcasts/codepunk.rss", false).items }
    let(:rss_item) { items.first }
    let!(:item) { Podcasts::EpisodeRssItem.from_item(rss_item) }

    it "does not raise error" do
      expect { described_class.call(podcast.id, item) }.not_to raise_error
    end

    it "does not create episode" do
      expect { described_class.call(podcast.id, item) }.not_to change(PodcastEpisode, :count)
    end
  end

  context "when attempting to create duplicate episodes" do
    let(:rss_item) { RSS::Parser.parse("spec/support/fixtures/podcasts/developertea.rss", false).items.first }
    let(:item) { Podcasts::EpisodeRssItem.from_item(rss_item) }
    let!(:episode) { create(:podcast_episode, title: "outdated title", media_url: item.enclosure_url) }

    before do
      stub_request(:head, item.enclosure_url).to_return(status: 200)
    end

    it "updates existing episode" do
      new_episode = described_class.call(podcast.id, item)
      expect(new_episode.id).to eq(episode.id)
    end

    it "updates columns" do
      new_episode = described_class.call(podcast.id, item)
      expect(new_episode.title).to eq(item.title)
    end

    it "keeps an existing publication timestamp when the feed date is invalid" do
      original_timestamp = episode.reload.published_at
      allow(item).to receive(:pubDate).and_return("not a date")

      new_episode = described_class.call(podcast.id, item)

      expect(new_episode.published_at).to eq(original_timestamp)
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
    let(:rss_item) { RSS::Parser.parse("spec/support/fixtures/podcasts/developertea.rss", false).items.first }
    let(:item) { Podcasts::EpisodeRssItem.from_item(rss_item) }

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
