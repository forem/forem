require "rails_helper"

RSpec.describe Ga::FallbackPayload do
  describe ".resolve_client_id" do
    it "generates a numeric <number>.<number> client_id when absent" do
      cookies = {}
      client_id = described_class.resolve_client_id(cookies)

      expect(client_id).to match(/\A\d+\.\d+\z/)
      expect(cookies[:client_id][:value]).to eq(client_id)
      expect(cookies[:client_id][:expires]).to be_within(5.seconds).of(1.year.from_now)
    end

    it "reuses a valid numeric client_id cookie" do
      cookies = { client_id: "987654321.1700000000" }
      expect(described_class.resolve_client_id(cookies)).to eq("987654321.1700000000")
    end

    it "migrates legacy non-numeric client_id cookies to GA4 format" do
      cookies = { client_id: "vHn78B1VRfEXk.98d5c928-ad27-4fd9-aa0d-7d427cab80d7" }
      client_id = described_class.resolve_client_id(cookies)

      expect(client_id).to match(/\A\d+\.\d+\z/)
      expect(client_id).not_to eq("vHn78B1VRfEXk.98d5c928-ad27-4fd9-aa0d-7d427cab80d7")
      expect(cookies[:client_id][:value]).to eq(client_id)
    end
  end

  describe ".resolve_session_id" do
    it "generates a numeric session_id with a sliding 30-minute cookie" do
      cookies = {}
      session_id = described_class.resolve_session_id(cookies)

      expect(session_id).to match(/\A\d+\z/)
      expect(cookies[:ga_session_id][:value]).to eq(session_id)
      expect(cookies[:ga_session_id][:expires]).to be_within(5.seconds).of(30.minutes.from_now)
    end

    it "reuses an existing numeric ga_session_id and refreshes expiry" do
      cookies = { ga_session_id: "1700000000" }
      expect(described_class.resolve_session_id(cookies)).to eq("1700000000")
      expect(cookies[:ga_session_id][:expires]).to be_within(5.seconds).of(30.minutes.from_now)
    end

    it "replaces an invalid ga_session_id cookie" do
      cookies = { ga_session_id: "not-a-timestamp" }
      session_id = described_class.resolve_session_id(cookies)

      expect(session_id).to match(/\A\d+\z/)
      expect(cookies[:ga_session_id][:value]).to eq(session_id)
    end
  end

  describe ".parse_user_location" do
    it "parses country and region from Fastly X-Client-Geo headers" do
      expect(described_class.parse_user_location("US-CA")).to eq("country_id" => "US", "region_id" => "US-CA")
      expect(described_class.parse_user_location("gb-eng")).to eq("country_id" => "GB", "region_id" => "GB-ENG")
      expect(described_class.parse_user_location("JP-13")).to eq("country_id" => "JP", "region_id" => "JP-13")
      expect(described_class.parse_user_location("GB")).to eq("country_id" => "GB")
    end

    it "returns nil for blank or malformed geo headers" do
      expect(described_class.parse_user_location(nil)).to be_nil
      expect(described_class.parse_user_location("")).to be_nil
      expect(described_class.parse_user_location("**")).to be_nil
      expect(described_class.parse_user_location("US-NO REGION")).to be_nil
      expect(described_class.parse_user_location("INVALID")).to be_nil
    end
  end

  describe ".normalize_page_location" do
    it "preserves full HTTP(S) URLs" do
      expect(
        described_class.normalize_page_location("https://dev.to/trends?q=1", "/trends", "https://dev.to"),
      ).to eq("https://dev.to/trends?q=1")
    end

    it "prepends base_app_url to relative paths" do
      expect(
        described_class.normalize_page_location("/trends?q=1", nil, "https://dev.to/"),
      ).to eq("https://dev.to/trends?q=1")
    end

    it "falls back to path when document_path is blank" do
      expect(
        described_class.normalize_page_location(nil, "/ben", "https://dev.to"),
      ).to eq("https://dev.to/ben")
    end
  end

  describe ".bot_user_agent?" do
    it "detects crawlers matching isBot.js and allows normal browsers" do
      expect(described_class.bot_user_agent?("Mozilla/5.0 (compatible; Googlebot/2.1)")).to be(true)
      expect(described_class.bot_user_agent?("Mozilla/5.0 (compatible; Bytespider)")).to be(true)
      expect(described_class.bot_user_agent?("GPTBot/1.0")).to be(true)
      expect(
        described_class.bot_user_agent?(
          "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36",
        ),
      ).to be(false)
      expect(described_class.bot_user_agent?(nil)).to be(false)
    end

    it "does not flag human CUBOT phones but still flags crawlers on them" do
      cubot_ua = "Mozilla/5.0 (Linux; Android 7.0; CUBOT CHEETAH 2 Build/NRD90M) " \
                 "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/63.0.3239.111 Mobile Safari/537.36"
      expect(described_class.bot_user_agent?(cubot_ua)).to be(false)
      underscore_ua = "Mozilla/5.0 (Linux; Android 9; CUBOT_NOTE_S Build/PPR1; wv)"
      expect(described_class.bot_user_agent?(underscore_ua)).to be(false)
      expect(described_class.bot_user_agent?("Mozilla/5.0 (compatible; Acubot/1.0)")).to be(true)
      expect(described_class.bot_user_agent?("#{cubot_ua} (compatible; Googlebot/2.1)")).to be(true)
    end
  end

  describe ".build" do
    it "builds clean GA4 event params and top-level options without null values" do
      event_params, options = described_class.build(
        raw_fields: {
          "page_title" => "Trends - DEV Community",
          "page_location" => "/trends",
          "page_path" => "/trends",
          "user_language" => "en-US",
          "referrer" => "https://www.google.com/",
          "user_agent" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
          "screen_resolution" => "1440x900"
        },
        session_id: "1733856000",
        base_app_url: "https://dev.to",
        user_id: 99,
        request_user_agent: "FallbackUA",
        geo_header: "US-NY",
        subforem_id: 1,
      )

      expect(event_params).to eq(
        "session_id" => "1733856000",
        "engagement_time_msec" => 100,
        "page_title" => "Trends - DEV Community",
        "page_location" => "https://dev.to/trends",
        "page_referrer" => "https://www.google.com/",
        "language" => "en-US",
        "screen_resolution" => "1440x900",
      )
      expect(options).to eq(
        "user_id" => "99",
        "user_agent" => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
        "user_location" => { "country_id" => "US", "region_id" => "US-NY" },
        "subforem_id" => 1,
      )
    end

    it "strips internal referrers, omits nil fields, and truncates long custom string params" do
      event_params, options = described_class.build(
        raw_fields: {
          "page_title" => nil,
          "page_location" => "https://dev.to/",
          "user_language" => "a" * 150,
          "referrer" => "https://dev.to/feed",
          "user_agent" => nil,
          "screen_resolution" => ""
        },
        session_id: "1733856000",
        base_app_url: "https://dev.to",
        user_id: nil,
        request_user_agent: "Browser/1.0",
        geo_header: nil,
        subforem_id: nil,
      )

      expect(event_params).to eq(
        "session_id" => "1733856000",
        "engagement_time_msec" => 100,
        "page_location" => "https://dev.to/",
        "language" => "a" * 100,
      )
      expect(options).to eq("user_agent" => "Browser/1.0")
    end
  end
end
