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
end
