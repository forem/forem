require "rails_helper"

RSpec.describe AgentPageReadRollup do
  let(:day) { 32.days.ago.to_date }
  let(:articles) { create_list(:article, 2) }

  def read(article, agent, agent_type, at: day.noon, **attributes)
    AgentPageRead.create!(article: article, path: article.path, page_type: "article", content_format: "markdown",
                          agent: agent, agent_type: agent_type, user_agent: "UA", counts_for: 10,
                          created_at: at, **attributes)
  end

  def stored
    AgentPageRead.pluck(:article_id, :path, :agent, :counts_for, :user_agent)
  end

  it "fails if new attributes would be lost" do
    considered = described_class::ATTRIBUTES_PRESERVED + described_class::ATTRIBUTES_DESTROYED
    expect(AgentPageRead.column_names.map(&:to_sym)).to match_array(considered)
  end

  it "keeps the article for agents reading for a person and merges crawlers across articles", :aggregate_failures do
    first, second = articles
    3.times { read(first, "claude-user", "user-triggered") }
    read(second, "claude-user", "user-triggered")
    articles.each do |article|
      read(article, "gptbot", "crawler")
      read(article, nil, "other-bot")
    end

    expect { described_class.rollup(day) }.not_to change { AgentPageRead.sum(:counts_for) }.from(80)
    expect(stored).to contain_exactly(
      [first.id, first.path, "claude-user", 30, nil],
      [second.id, second.path, "claude-user", 10, "UA"],
      [nil, nil, "gptbot", 20, nil],
      [nil, nil, nil, 20, nil],
    )
    expect(AgentPageRead.pluck(:created_at).map(&:to_date).uniq).to eq([day])
    expect(described_class.rollup(day)).to eq(0)
  end

  it "leaves other days and different formats alone" do
    article = articles.first
    read(article, "gptbot", "crawler")
    read(article, "gptbot", "crawler", content_format: "html")
    read(article, "gptbot", "crawler", at: day.next_day.noon)

    expect { described_class.rollup(day) }.not_to change(AgentPageRead, :count)
  end
end
