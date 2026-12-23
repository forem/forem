require "rails_helper"

RSpec.describe AgentPageReadRollupWorker, type: :worker do
  include_examples "#enqueues_on_correct_queue", "low_priority"

  def read(day)
    AgentPageRead.create!(path: "/", page_type: "feed", content_format: "markdown", agent: "gptbot",
                          agent_type: "crawler", counts_for: 10, created_at: day.noon)
  end

  it "compacts reads 32 to 38 days old, including days missed by earlier runs" do
    2.times { [31, 32, 38].each { |days| read(Date.current - days) } }
    sidekiq_perform_enqueued_jobs { described_class.new.perform }
    expect(AgentPageRead.order(:created_at).pluck(:counts_for)).to eq([20, 20, 10, 10])
  end

  it "gives each day its own job, so one failing day can't block or lose another" do
    Timecop.freeze do
      described_class.new.perform
      days = (32..38).map { |age| [(Date.current - age).iso8601] }
      expect(described_class.jobs.pluck("args")).to eq(days)
    end
  end
end
