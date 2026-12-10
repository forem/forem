require "rails_helper"

RSpec.describe Ga::TrackEventWorker do
  let(:tracking_service) { instance_double(Ga::TrackingService, track_event: nil) }

  before do
    allow(Settings::General).to receive_messages(ga_analytics_4_id: "G-TEST", ga_api_secret: "secret")
    allow(Ga::TrackingService).to receive(:new).and_return(tracking_service)
  end

  it "passes top-level options and subforem-scoped settings to Ga::TrackingService" do
    allow(Settings::General).to receive(:ga_analytics_4_id).with(subforem_id: 3).and_return("G-SUBFOREM")
    allow(Settings::General).to receive(:ga_api_secret).with(subforem_id: 3).and_return("sub-secret")

    described_class.new.perform(
      "123456.1733856000",
      { "session_id" => "1733856000", "engagement_time_msec" => 100, "page_location" => "https://sub.example.com/" },
      {
        "user_id" => "42",
        "user_agent" => "Mozilla/5.0",
        "user_location" => { "country_id" => "US", "region_id" => "US-CA" },
        "subforem_id" => 3
      },
    )

    expect(Ga::TrackingService).to have_received(:new).with(
      "G-SUBFOREM",
      "sub-secret",
      "123456.1733856000",
      user_id: "42",
      user_agent: "Mozilla/5.0",
      user_location: { "country_id" => "US", "region_id" => "US-CA" },
    )
    expect(tracking_service).to have_received(:track_event).with(
      "page_view",
      { "session_id" => "1733856000", "engagement_time_msec" => 100, "page_location" => "https://sub.example.com/" },
    )
  end

  it "remains compatible with legacy 2-argument jobs in flight during deploy" do
    described_class.new.perform("123456.1733856000", { "page_title" => "Example", "user_id" => nil })

    expect(Ga::TrackingService).to have_received(:new).with(
      "G-TEST",
      "secret",
      "123456.1733856000",
      user_id: nil,
      user_agent: nil,
      user_location: nil,
    )
    expect(tracking_service).to have_received(:track_event).with(
      "page_view",
      { "page_title" => "Example", "user_id" => nil },
    )
  end

  it "skips bot user agents" do
    described_class.new.perform(
      "123456.1733856000",
      { "page_location" => "https://dev.to/" },
      { "user_agent" => "Mozilla/5.0 (compatible; Googlebot/2.1)" },
    )

    expect(Ga::TrackingService).not_to have_received(:new)
  end

  it "no-ops when GA4 settings are blank" do
    allow(Settings::General).to receive_messages(ga_analytics_4_id: nil, ga_api_secret: nil)

    described_class.new.perform("123456.1733856000", { "page_location" => "https://dev.to/" }, {})

    expect(Ga::TrackingService).not_to have_received(:new)
  end
end
