require "rails_helper"

RSpec.describe Ga::TrackingService do
  let(:measurement_id) { "G-TEST123456" }
  let(:api_secret) { "test-secret" }
  let(:client_id) { "1234567890.1733856000" }

  describe "#build_payload" do
    it "builds a GA4 Measurement Protocol payload with top-level context and no null params" do
      service = described_class.new(
        measurement_id,
        api_secret,
        client_id,
        user_id: 42,
        user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
        user_location: { "country_id" => "US", "region_id" => "US-CA" },
      )

      payload = service.build_payload(
        "page_view",
        {
          "session_id" => "1733856000",
          "engagement_time_msec" => 100,
          "page_title" => "Trends - DEV Community",
          "page_location" => "https://dev.to/trends",
          "page_referrer" => nil,
          "language" => "",
          "screen_resolution" => "1440x900"
        },
      )

      expect(payload).to eq(
        client_id: client_id,
        user_id: "42",
        user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
        user_location: { "country_id" => "US", "region_id" => "US-CA" },
        events: [
          {
            name: "page_view",
            params: {
              "session_id" => "1733856000",
              "engagement_time_msec" => 100,
              "page_title" => "Trends - DEV Community",
              "page_location" => "https://dev.to/trends",
              "screen_resolution" => "1440x900"
            }
          },
        ],
      )
    end

    it "omits optional top-level fields when absent or invalid" do
      service = described_class.new(
        measurement_id,
        api_secret,
        client_id,
        user_id: nil,
        user_agent: "",
        user_location: { "country_id" => "INVALID", "region_id" => "BAD" },
      )

      payload = service.build_payload("page_view", { "session_id" => "1733856000", "engagement_time_msec" => 100 })

      expect(payload).to eq(
        client_id: client_id,
        events: [
          {
            name: "page_view",
            params: {
              "session_id" => "1733856000",
              "engagement_time_msec" => 100
            }
          },
        ],
      )
    end

    it "drops an invalid region_id while keeping a valid country_id" do
      service = described_class.new(
        measurement_id,
        api_secret,
        client_id,
        user_location: { "country_id" => "US", "region_id" => "NO REGION" },
      )

      payload = service.build_payload("page_view", {})
      expect(payload[:user_location]).to eq("country_id" => "US")
    end
  end

  describe "#track_event" do
    it "POSTs the JSON payload to the GA4 Measurement Protocol endpoint via Net::HTTP" do
      stub = stub_request(:post, "https://www.google-analytics.com/mp/collect")
        .with(
          query: { "measurement_id" => measurement_id, "api_secret" => api_secret },
          headers: { "Content-Type" => "application/json" },
          body: {
            client_id: client_id,
            events: [
              {
                name: "page_view",
                params: {
                  session_id: "1733856000",
                  engagement_time_msec: 100,
                  page_location: "https://dev.to/trends"
                }
              },
            ],
            user_id: "7",
            user_agent: "Mozilla/5.0",
            user_location: { country_id: "GB" }
          }.to_json,
        )
        .to_return(status: 204, body: "")

      service = described_class.new(
        measurement_id,
        api_secret,
        client_id,
        user_id: "7",
        user_agent: "Mozilla/5.0",
        user_location: { "country_id" => "GB" },
      )

      response = service.track_event(
        "page_view",
        {
          "session_id" => "1733856000",
          "engagement_time_msec" => 100,
          "page_location" => "https://dev.to/trends",
          "page_referrer" => nil
        },
      )

      expect(stub).to have_been_requested
      expect(response.code).to eq("204")
    end
  end
end
