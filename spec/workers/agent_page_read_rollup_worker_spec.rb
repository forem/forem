require "rails_helper"

RSpec.describe AgentPageReadRollupWorker, type: :worker do
  include_examples "#enqueues_on_correct_queue", "low_priority"

  it "compacts the day 32 days ago" do
    allow(AgentPageReadRollup).to receive(:rollup)
    described_class.new.perform
    expect(AgentPageReadRollup).to have_received(:rollup).with(Date.current - 32.days)
  end
end
