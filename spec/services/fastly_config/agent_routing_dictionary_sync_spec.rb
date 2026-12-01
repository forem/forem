require "rails_helper"

RSpec.describe FastlyConfig::AgentRoutingDictionarySync, type: :service do
  let(:fastly) { instance_double(Fastly) }
  let(:service) { instance_double(Fastly::Service) }
  let(:active_version) { instance_double(Fastly::Version, active?: true, number: 12) }
  let(:dictionary) { instance_double(Fastly::Dictionary, id: "dict_123", name: "forem_agent_routing") }

  before do
    Settings::General.where(var: Settings::General::GLOBAL_AGENT_PAGE_SETTINGS.keys.map(&:to_s)).delete_all
    Settings::General.clear_cache
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("AGENT_PAGES_FETCHER_KEY").and_return(nil)
    allow(ApplicationConfig).to receive(:[]).with("FASTLY_API_KEY").and_return("api-key")
    allow(ApplicationConfig).to receive(:[]).with("FASTLY_SERVICE_ID").and_return("svc-1")
    allow(fastly).to receive(:get_service).with("svc-1").and_return(service)
    allow(service).to receive(:versions).and_return([active_version])
    allow(fastly).to receive(:get_dictionary).with("svc-1", 12, "forem_agent_routing").and_return(dictionary)
  end

  it "skips cleanly when Fastly credentials are not configured" do
    allow(ApplicationConfig).to receive(:[]).with("FASTLY_API_KEY").and_return(nil)

    result = described_class.call(fastly: fastly)
    expect(result.status).to eq(:skipped)
    expect(result).to be_success
  end

  it "adds desired items, updates changed items, and deletes stale items" do
    Settings::General.agent_pages_enabled = true
    Settings::General.agent_pages_enabled_user_agents = %w[chatgpt-user]
    Settings::General.agent_pages_html_user_agents = %w[google-agent]

    stale_item = instance_double(Fastly::DictionaryItem, item_key: "claudebot", item_value: "1")
    changed_item = instance_double(Fastly::DictionaryItem, item_key: "__enabled__", item_value: "0")
    allow(changed_item).to receive(:item_value=)

    allow(dictionary).to receive(:items).and_return([stale_item, changed_item])
    allow(fastly).to receive(:create_dictionary_item)
    allow(fastly).to receive(:update_dictionary_item)
    allow(fastly).to receive(:delete_dictionary_item).and_return(true)

    result = described_class.call(fastly: fastly)

    expect(result.status).to eq(:synced)
    expect(result.added).to eq(2)
    expect(result.updated).to eq(1)
    expect(result.deleted).to eq(1)
    expect(fastly).to have_received(:create_dictionary_item).with(
      service_id: "svc-1", dictionary_id: "dict_123", item_key: "chatgpt-user", item_value: "1",
    )
    expect(fastly).to have_received(:create_dictionary_item).with(
      service_id: "svc-1", dictionary_id: "dict_123", item_key: "html:google-agent", item_value: "1",
    )
    expect(fastly).to have_received(:update_dictionary_item).with(changed_item)
    expect(fastly).to have_received(:delete_dictionary_item).with(stale_item)
  end

  it "returns missing_dictionary status cleanly if forem_agent_routing has not been created yet" do
    allow(fastly).to receive(:get_dictionary).and_raise(Fastly::Error.new('{"msg":"Record not found"}'))

    result = described_class.call(fastly: fastly)
    expect(result.status).to eq(:missing_dictionary)
    expect(result).not_to be_success
  end

  it "returns an error when delete_dictionary_item returns false" do
    stale_item = instance_double(Fastly::DictionaryItem, item_key: "__enabled__", item_value: "1")
    allow(dictionary).to receive(:items).and_return([stale_item])
    allow(fastly).to receive(:delete_dictionary_item).with(stale_item).and_return(false)

    result = described_class.call(fastly: fastly)

    expect(result.status).to eq(:error)
    expect(result.deleted).to eq(0)
    expect(result).not_to be_success
    expect(result.error).to include("__enabled__")
  end

  it "skips deleting __enabled__ and reconciles if routing is re-enabled mid-sync" do
    enabled_item = instance_double(Fastly::DictionaryItem, item_key: "__enabled__", item_value: "1")
    stale_item = instance_double(Fastly::DictionaryItem, item_key: "claudebot", item_value: "1")

    allow(dictionary).to receive(:items).and_return([enabled_item, stale_item], [enabled_item])
    allow(fastly).to receive(:create_dictionary_item)
    allow(fastly).to receive(:update_dictionary_item)
    allow(fastly).to receive(:delete_dictionary_item).and_return(true)

    # First read (start of pass 1): disabled; second read (before delete) & pass 2: re-enabled.
    allow(AgentPages::Config).to receive(:fastly_dictionary_entries).and_return(
      {},
      { "__enabled__" => "1", "chatgpt-user" => "1" },
      { "__enabled__" => "1", "chatgpt-user" => "1" },
      { "__enabled__" => "1", "chatgpt-user" => "1" },
    )

    result = described_class.call(fastly: fastly)

    expect(result.status).to eq(:synced)
    expect(fastly).not_to have_received(:delete_dictionary_item).with(enabled_item)
    expect(fastly).to have_received(:delete_dictionary_item).with(stale_item).once
    expect(fastly).to have_received(:create_dictionary_item).with(
      service_id: "svc-1", dictionary_id: "dict_123", item_key: "chatgpt-user", item_value: "1",
    )
  end
end
