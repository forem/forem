require "rails_helper"

RSpec.describe "Fastly tasks", type: :task do
  before do
    Rake.application["fastly:update_configs"].reenable
    Rake.application["fastly:sync_agent_routing"].reenable
    allow(FastlyConfig::Update).to receive(:call)
    allow(FastlyConfig::AgentRoutingDictionarySync).to receive(:call).and_return(
      FastlyConfig::AgentRoutingDictionarySync::Result.new(
        status: :synced, added: 0, updated: 0, deleted: 0, error: nil,
      ),
    )
  end

  describe "#update_configs" do
    it "doesn't run if Fastly isn't configured" do
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_API_KEY").and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_SERVICE_ID").and_return(nil)

      Rake::Task["fastly:update_configs"].invoke

      expect(FastlyConfig::Update).not_to have_received(:call)
    end

    it "doesn't run if SKIP_FASTLY_CONFIG_UPDATE is set" do
      allow(ENV).to receive(:[]).with("SKIP_FASTLY_CONFIG_UPDATE").and_return("true")

      Rake::Task["fastly:update_configs"].invoke

      expect(FastlyConfig::Update).not_to have_received(:call)
    end

    it "does run if Fastly is configured" do
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_API_KEY").and_return("123")
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_SERVICE_ID").and_return("123")

      Rake::Task["fastly:update_configs"].invoke

      expect(FastlyConfig::Update).to have_received(:call)
      expect(FastlyConfig::AgentRoutingDictionarySync).to have_received(:call)
    end

    it "raises when the agent routing dictionary sync fails" do
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_API_KEY").and_return("123")
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_SERVICE_ID").and_return("123")
      allow(FastlyConfig::AgentRoutingDictionarySync).to receive(:call).and_return(
        FastlyConfig::AgentRoutingDictionarySync::Result.new(
          status: :error, added: 0, updated: 0, deleted: 0, error: "Fastly API rejected delete",
        ),
      )

      expect do
        Rake::Task["fastly:update_configs"].invoke
      end.to raise_error(RuntimeError, /Fastly agent routing sync failed: Fastly API rejected delete/)
    end
  end

  describe "#sync_agent_routing" do
    it "syncs the agent routing dictionary when Fastly is configured" do
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_API_KEY").and_return("123")
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_SERVICE_ID").and_return("123")

      Rake::Task["fastly:sync_agent_routing"].invoke

      expect(FastlyConfig::AgentRoutingDictionarySync).to have_received(:call)
    end
  end
end
