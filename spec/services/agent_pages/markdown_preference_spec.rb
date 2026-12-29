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

  it "honors HTML preference, wildcards, and non-markdown media types", :aggregate_failures do
    [
      "text/html, text/markdown;q=0.5",
      "text/markdown; charset=utf-8; q=0.1, text/*;q=0.8",
      "*/*",
      "text/markdown;q=0, */*",
      "image/png",
      "",
      nil,
    ].each do |accept|
      expect(described_class.preferred?(accept)).to be(false), "expected #{accept.inspect} not to prefer markdown"
    end
  end

  it "prefers markdown when its quality meets or exceeds HTML and existing formats", :aggregate_failures do
    expect(described_class.preferred?("text/markdown")).to be(true)
    expect(described_class.preferred?("text/html, text/markdown")).to be(true)
    expect(described_class.preferred?("text/markdown, application/json;q=0.5")).to be(true)
    expect(described_class.preferred?("application/json, text/markdown;q=0.1", existing: Mime[:json])).to be(false)
    expect(described_class.preferred?("text/x-json, text/markdown;q=0.1", existing: Mime[:json])).to be(false)
    expect(described_class.preferred?("application/json;q=0.5, text/markdown;q=0.9", existing: Mime[:json])).to be(true)
  end
end
