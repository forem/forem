require "rails_helper"

RSpec.describe AgentPages::SyncFastlyRoutingWorker, type: :worker do
  it "uses until_and_while_executing with server rescheduling to prevent concurrent dictionary races" do
    options = described_class.get_sidekiq_options
    expect(options["lock"]).to eq(:until_and_while_executing)
    expect(options["on_conflict"]).to eq({ client: :log, server: :reschedule })
  end

  it "returns cleanly when sync succeeds or is skipped" do
    %i[synced skipped].each do |status|
      result = FastlyConfig::AgentRoutingDictionarySync::Result.new(
        status: status, added: 0, updated: 0, deleted: 0, error: nil,
      )
      allow(FastlyConfig::AgentRoutingDictionarySync).to receive(:call).and_return(result)

      expect { described_class.new.perform }.not_to raise_error
    end
  end

  it "raises SyncError when sync fails so Sidekiq retries" do
    result = FastlyConfig::AgentRoutingDictionarySync::Result.new(
      status: :error, added: 0, updated: 0, deleted: 0, error: "Fastly 500",
    )
    allow(FastlyConfig::AgentRoutingDictionarySync).to receive(:call).and_return(result)

    expect { described_class.new.perform }.to raise_error(described_class::SyncError, /Fastly 500/)
  end
end
