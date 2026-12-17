require "rails_helper"
require "nokogiri"

RSpec.describe TwitchTag, type: :liquid_tag do
  let(:clip_slug) { "CuteSpicyNostrilDoritosChip" }
  let(:video_id) { "1196406756" }

  def assert_parses_clip(slug, token)
    liquid = Liquid::Template.parse("{% twitch #{token} %}").render
    expect(liquid).to include "https://clips.twitch.tv/embed?clip=#{slug}&amp;parent=forem.test&amp;autoplay=false"
  end

  def assert_parses_video(id, token)
    liquid = Liquid::Template.parse("{% twitch #{token} %}").render
    expect(liquid).to include "https://player.twitch.tv/?video=#{id}&amp;parent=forem.test&amp;autoplay=false"
  end

  context "when twitch clip slug passed in" do
    it "accepts slug" do
      assert_parses_clip clip_slug, clip_slug
    end

    it "accepts slug with wonky whitespace" do
      assert_parses_clip clip_slug, " #{clip_slug}  \t"
    end
  end

  context "when twitch video id passed in" do
    it "accepts id" do
      assert_parses_video video_id, video_id
    end

    it "accepts id with wonky whitespace" do
      assert_parses_video video_id, " #{video_id}  \t"
    end
  end

  it "prevents param injection" do
    assert_parses_clip clip_slug, "#{clip_slug}&autoplay=true"
    assert_parses_video video_id, "#{video_id}&muted=true"
  end

  context "when Twitch player URL has reordered query params" do
    it "accepts player url with parent param before video param" do
      url = "https://player.twitch.tv/?parent=localhost&video=#{video_id}&autoplay=false"
      assert_parses_video video_id, url
    end

    it "accepts player url with multiple params before video param" do
      url = "https://player.twitch.tv/?autoplay=false&parent=localhost&video=#{video_id}"
      assert_parses_video video_id, url
    end

    it "rejects non-Twitch URLs containing player.twitch.tv in the path" do
      url = "https://example.com/player.twitch.tv/?video=#{video_id}"
      expect do
        Liquid::Template.parse("{% twitch #{url} %}").render
      end.to raise_error(StandardError, I18n.t("liquid_tags.twitch_tag.invalid_twitch_id"))
    end
  end

  context "when a clip slug has underscores" do
    let(:underscore_slug) { "BloodyAlluringCrabHumbleLife-1_SGh8nQnq8UJ4Zf" }

    it "accepts the bare slug" do
      assert_parses_clip underscore_slug, underscore_slug
    end

    it "keeps the whole slug from a channel clip url" do
      assert_parses_clip underscore_slug, "https://www.twitch.tv/some_channel/clip/#{underscore_slug}"
    end

    it "keeps the whole slug from a clips.twitch.tv embed url" do
      assert_parses_clip underscore_slug, "https://clips.twitch.tv/embed?clip=#{underscore_slug}&parent=example.com"
    end
  end

  context "when given the share link of a clip" do
    it "accepts clips.twitch.tv with the slug in the path" do
      assert_parses_clip clip_slug, "https://clips.twitch.tv/#{clip_slug}"
    end

    it "ignores tracking params on the share link" do
      assert_parses_clip clip_slug, "https://clips.twitch.tv/#{clip_slug}?filter=clips&range=7d&sort=time"
    end

    it "accepts a channel clip url with listing params" do
      url = "https://www.twitch.tv/ninja/clip/#{clip_slug}?filter=clips&range=7d&sort=time"
      assert_parses_clip clip_slug, url
    end

    it "accepts the embed url when clip is not the first param" do
      assert_parses_clip clip_slug, "https://clips.twitch.tv/embed?parent=example.com&clip=#{clip_slug}"
    end
  end

  context "when the url uses plain http" do
    it "accepts an http player url and still renders an https iframe" do
      assert_parses_video video_id, "http://player.twitch.tv/?video=#{video_id}"
    end

    it "accepts an http player url with reordered params" do
      assert_parses_video video_id, "http://player.twitch.tv/?parent=localhost&video=#{video_id}"
    end

    it "accepts an http clip share link" do
      assert_parses_clip clip_slug, "http://clips.twitch.tv/#{clip_slug}"
    end

    it "accepts an http clip embed url" do
      assert_parses_clip clip_slug, "http://clips.twitch.tv/embed?parent=localhost&clip=#{clip_slug}"
    end

    it "accepts http video urls on www, mobile and bare hosts" do
      %w[www.twitch.tv m.twitch.tv twitch.tv].each do |host|
        assert_parses_video video_id, "http://#{host}/videos/#{video_id}"
      end
    end

    it "accepts http clip urls on www, mobile and bare hosts" do
      %w[www.twitch.tv m.twitch.tv twitch.tv].each do |host|
        assert_parses_clip clip_slug, "http://#{host}/ninja/clip/#{clip_slug}"
      end
    end
  end

  context "when the url uses another twitch host" do
    it "accepts a video url without www" do
      assert_parses_video video_id, "https://twitch.tv/videos/#{video_id}"
    end

    it "accepts a mobile video url" do
      assert_parses_video video_id, "https://m.twitch.tv/videos/#{video_id}"
    end

    it "accepts a mobile clip url" do
      assert_parses_clip clip_slug, "https://m.twitch.tv/ninja/clip/#{clip_slug}"
    end

    it "accepts a video url with listing params" do
      assert_parses_video video_id, "https://www.twitch.tv/videos/#{video_id}?filter=archives&sort=time"
    end
  end

  context "when a video url has a start time" do
    def rendered_for(url)
      Liquid::Template.parse("{% twitch #{url} %}").render
    end

    it "starts the player at the t param" do
      expect(rendered_for("https://www.twitch.tv/videos/#{video_id}?t=1h2m3s"))
        .to include "https://player.twitch.tv/?video=#{video_id}&amp;parent=forem.test&amp;autoplay=false&amp;time=1h2m3s"
    end

    it "accepts the time param on the player url" do
      expect(rendered_for("https://player.twitch.tv/?video=#{video_id}&time=45s"))
        .to include "&amp;autoplay=false&amp;time=45s"
    end

    it "accepts a start time of minutes and seconds only" do
      expect(rendered_for("https://www.twitch.tv/videos/#{video_id}?t=12m30s"))
        .to include "&amp;time=12m30s"
    end

    it "drops a start time it cannot read" do
      expect(rendered_for("https://www.twitch.tv/videos/#{video_id}?t=soon\"onload"))
        .not_to include "time="
    end

    it "drops an empty start time" do
      expect(rendered_for("https://www.twitch.tv/videos/#{video_id}?t="))
        .not_to include "time="
    end
  end

  context "when the input is not an embeddable twitch address" do
    [
      "https://www.twitch.tv/ninja",
      "https://www.twitch.tv/videos/not-a-number",
      "https://clips.twitch.tv/embed",
      "https://player.twitch.tv/?channel=ninja",
      "https://example.com/videos/1196406756",
      "https://eviltwitch.tv/videos/1196406756",
      "https://www.twitch.tv.example.com/videos/1196406756",
      "not a twitch thing",
    ].each do |input|
      it "rejects #{input}" do
        expect do
          Liquid::Template.parse("{% twitch #{input} %}").render
        end.to raise_error(StandardError, I18n.t("liquid_tags.twitch_tag.invalid_twitch_id"))
      end
    end

    it "rejects an empty input" do
      expect do
        Liquid::Template.parse("{% twitch %}").render
      end.to raise_error(StandardError, I18n.t("liquid_tags.twitch_tag.invalid_twitch_id"))
    end
  end

  describe "REGISTRY_REGEXP" do
    it "does not match a url that only contains a twitch address further along" do
      expect(described_class::REGISTRY_REGEXP).not_to match("https://example.com/?next=https://clips.twitch.tv/#{clip_slug}")
    end
  end
end
