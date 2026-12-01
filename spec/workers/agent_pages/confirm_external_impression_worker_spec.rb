require "rails_helper"

RSpec.describe AgentPages::ConfirmExternalImpressionWorker, type: :worker do
  let(:confirm_url) { "https://partner.example.com/v1/confirm" }

  before do
    Settings::General.where(var: Settings::General::GLOBAL_AGENT_PAGE_SETTINGS.keys.map(&:to_s)).delete_all
    Settings::General.clear_cache
    Settings::General.agent_pages_external_confirm_url = confirm_url
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("AGENT_PAGES_EXTERNAL_API_KEY").and_return("secret-key")
    allow(ApplicationConfig).to receive(:[]).with("AGENT_PAGES_EXTERNAL_API_AUTH_HEADER").and_return("x-partner-key")
  end

  it "POSTs the impression_id to the configured HTTPS confirmation endpoint via SafeHttp" do
    fake_response = instance_double(HTTParty::Response, code: 200)
    allow(SafeHttp).to receive(:post).and_return(fake_response)

    described_class.new.perform("imp_123")

    expect(SafeHttp).to have_received(:post).with(
      confirm_url,
      hash_including(
        headers: hash_including("x-partner-key" => "secret-key", "Content-Type" => "application/json"),
        body: { impression_ids: ["imp_123"] }.to_json,
      ),
    )
  end

  it "does nothing when confirm_url is blank" do
    Settings::General.agent_pages_external_confirm_url = ""
    allow(SafeHttp).to receive(:post)

    described_class.new.perform("imp_123")
    expect(SafeHttp).not_to have_received(:post)
  end

  it "raises RetryableConfirmationError on transient 5xx and 429 responses so Sidekiq retries" do
    [429, 503].each do |status|
      fake_response = instance_double(HTTParty::Response, code: status)
      allow(SafeHttp).to receive(:post).and_return(fake_response)

      expect do
        described_class.new.perform("imp_retry_#{status}")
      end.to raise_error(described_class::RetryableConfirmationError, /status=#{status}/)
    end
  end

  it "logs without retrying on permanent 4xx rejections and blocked URL errors" do
    fake_response = instance_double(HTTParty::Response, code: 400)
    allow(SafeHttp).to receive(:post).and_return(fake_response)
    expect { described_class.new.perform("imp_bad_req") }.not_to raise_error

    allow(SafeHttp).to receive(:post).and_raise(SafeHttp::BlockedUrlError, "Blocked")
    expect { described_class.new.perform("imp_blocked") }.not_to raise_error
  end
end
