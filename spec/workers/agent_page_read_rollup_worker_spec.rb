require "rails_helper"

RSpec.describe AgentPageReadRollupWorker, type: :worker do
  subject(:worker) { described_class.new }

  include_examples "#enqueues_on_correct_queue", "low_priority"

  def read(day)
    AgentPageRead.create!(path: "/", page_type: "feed", content_format: "markdown", agent: "gptbot",
                          agent_type: "crawler", counts_for: 10, created_at: day.noon)
  end

  it "compacts reads once they are 32 days old and leaves newer ones alone" do
    2.times { [31, 32].each { |days| read(Date.current - days) } }
    worker.perform
    expect(AgentPageRead.order(:created_at).pluck(:counts_for)).to eq([20, 10, 10])
  end

  it "picks up a day that an earlier run failed to compact", :aggregate_failures do
    2.times { read(Date.current - 32) }
    allow(AgentPageReadRollup).to receive(:rollup).and_raise(ActiveRecord::QueryCanceled)
    expect { worker.perform }.to raise_error(ActiveRecord::QueryCanceled)

    allow(AgentPageReadRollup).to receive(:rollup).and_call_original
    Timecop.travel(1.day.from_now) { 2.times { worker.perform } }
    expect(AgentPageRead.pluck(:counts_for)).to eq([20])
  end
end
