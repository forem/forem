require "rails_helper"

RSpec.describe Events::Billboards::LiveStream do
  let(:start_time) { Time.utc(2026, 4, 16, 18, 30, 0) } # 2:30 PM ET
  
  let(:event) do
    create(:event,
           title: "Live Coding Session",
           description: "Watch us code live.",
           event_name_slug: "live-code",
           event_variation_slug: "04-16-2026",
           primary_stream_url: "https://www.youtube.com/embed/q6HJWch0bdM?autoplay=1",
           start_time: start_time)
  end

  subject(:service) { described_class.new(event) }

  describe "#feed_html" do
    it "generates the HTML with correct timezone hours infused in the initial javascript" do
      html = service.feed_html
      
      expect(html).to include("Live Coding Session")
      expect(html).to include("Watch us code live.")
      expect(html).to include("href=\"/events/live-code/04-16-2026\"")
      expect(html).to include("id=\"overlay-feed-#{event.id}\"")
      expect(html).to include("id=\"player-container-feed-#{event.id}\"")
      
      # The script passes the absolute start timestamp
      expect(html).to include("const TARGET_TIME = new Date(#{event.start_time.iso8601.to_json}).getTime();")
      expect(html).to include("const IFRAME_SRC = #{event.primary_stream_url.to_json};")
    end

    it "queries DOM elements dynamically inside update() to avoid stale references across soft navigation" do
      html = service.feed_html

      expect(html).to match(
        /function update\(\)\s*\{\s*const overlay = document\.getElementById\("overlay-feed-#{event.id}"\);/m,
      )
      expect(html).to include("const playerContainer = document.getElementById(\"player-container-feed-#{event.id}\");")
    end

    it "resolves Twitch parent domains dynamically from window.location for custom domains" do
      twitch_event = create(:event,
                            title: "MLH Live",
                            description: "Watch MLH live.",
                            event_name_slug: "mlh-live",
                            event_variation_slug: "2026",
                            primary_stream_url: "https://twitch.tv/mlh",
                            start_time: start_time)
      html = described_class.new(twitch_event).feed_html

      expect(html).to include("addHost(window.location.hostname);")
      expect(html).to include('url.searchParams.delete("parent");')
      expect(html).to include('url.searchParams.append("parent", parent);')
      expect(html).to include('matchesAllowedHost(url.hostname, ["twitch.tv"])')
    end
  end

  describe "#post_html" do
    it "generates the HTML with correct timezone hours infused in the initial javascript" do
      html = service.post_html
      
      expect(html).to include("Live Coding Session")
      expect(html).to include("Watch us code live.")
      expect(html).to include("href=\"/events/live-code/04-16-2026\"")
      expect(html).to include("id=\"overlay-post-#{event.id}\"")
      expect(html).to include("id=\"player-container-post-#{event.id}\"")
      
      expect(html).to include("const TARGET_TIME = new Date(#{event.start_time.iso8601.to_json}).getTime();")
      expect(html).to include("const IFRAME_SRC = #{event.primary_stream_url.to_json};")
    end

    it "queries DOM elements dynamically inside update() to avoid stale references across soft navigation" do
      html = service.post_html

      expect(html).to match(
        /function update\(\)\s*\{\s*const overlay = document\.getElementById\("overlay-post-#{event.id}"\);/m,
      )
      expect(html).to include("const playerContainer = document.getElementById(\"player-container-post-#{event.id}\");")
    end

    it "resolves Twitch parent domains dynamically from window.location for custom domains" do
      twitch_event = create(:event,
                            title: "MLH Live",
                            description: "Watch MLH live.",
                            event_name_slug: "mlh-live-post",
                            event_variation_slug: "2026",
                            primary_stream_url: "https://twitch.tv/mlh",
                            start_time: start_time)
      html = described_class.new(twitch_event).post_html

      expect(html).to include("addHost(window.location.hostname);")
      expect(html).to include('url.searchParams.delete("parent");')
      expect(html).to include('url.searchParams.append("parent", parent);')
      expect(html).to include('matchesAllowedHost(url.hostname, ["twitch.tv"])')
    end
  end

  describe "#minimized_post_html" do
    it "generates the minimized persistent HTML with client-side domain resolution" do
      twitch_event = create(:event,
                            title: "MLH Live",
                            description: "Watch MLH live.",
                            event_name_slug: "mlh-live-min",
                            event_variation_slug: "2026",
                            primary_stream_url: "https://twitch.tv/mlh",
                            start_time: start_time)
      html = described_class.new(twitch_event).minimized_post_html

      expect(html).to include("id=\"overlay-minimized-#{twitch_event.id}\"")
      expect(html).to include("id=\"player-container-minimized-#{twitch_event.id}\"")
      expect(html).to include("id=\"live-indicator-minimized-#{twitch_event.id}\"")
      overlay_id = "overlay-minimized-#{twitch_event.id}"
      expect(html).to match(
        /function update\(\)\s*\{\s*const overlay = document\.getElementById\("#{overlay_id}"\);/m,
      )
      expect(html).to include("addHost(window.location.hostname);")
      expect(html).to include('url.searchParams.delete("parent");')
      expect(html).to include('url.searchParams.append("parent", parent);')
    end
  end
end
