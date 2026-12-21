require "rails_helper"

RSpec.describe AgentPages::MarkdownPreference do
  it "treats malformed parameters as absent instead of raising" do
    ["text/markdown;;q=1", "text/markdown; ;q=1", "text/markdown;q", ";, text/markdown;=", "text/markdown;q=abc"]
      .each { |accept| expect { described_class.preferred?(accept) }.not_to raise_error }
    expect(described_class.preferred?("text/markdown;;q=1")).to be(true)
    expect(described_class.preferred?("text/markdown, text/html;;q=0.5")).to be(true)
    expect(described_class.preferred?("text/markdown;q=abc")).to be(false)
  end

  it "keeps the highest quality when a media type is repeated" do
    accept = "text/html;q=0.9, text/html;level=1;q=0.2, text/markdown;q=0.5"
    expect(described_class.preferred?(accept)).to be(false)
  end
end
