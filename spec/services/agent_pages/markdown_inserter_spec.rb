require "rails_helper"

RSpec.describe AgentPages::MarkdownInserter do
  let(:ad_block) { "Sponsored: Acme Cloud.\n\n- Fast deploys. [Docs](https://acme.example.com?bb=1)" }

  it "inserts verbatim after the Nth body paragraph while skipping headings" do
    body = <<~MD.strip
      ## Intro Heading

      First paragraph text.

      ### Subheading

      Second paragraph text.

      Third paragraph text.
    MD

    result = described_class.insert(body, ad_block, placement: "after_paragraph:2")

    expect(result).to eq(<<~MD.strip)
      ## Intro Heading

      First paragraph text.

      ### Subheading

      Second paragraph text.

      #{ad_block}

      Third paragraph text.
    MD
  end

  it "never splits inside fenced code blocks containing blank lines" do
    body = <<~MD.strip
      First paragraph.

      ```ruby
      def hello
        "world"
      end

      puts hello
      ```

      Second paragraph.

      Third paragraph.
    MD

    result = described_class.insert(body, ad_block, placement: "after_paragraph:2")

    expect(result).to include("```ruby\ndef hello\n  \"world\"\nend\n\nputs hello\n```")
    expect(result.index(ad_block)).to be > result.index("Second paragraph.")
    expect(result.index(ad_block)).to be < result.index("Third paragraph.")
  end

  it "appends at the end when the body has fewer paragraphs than requested" do
    body = "Only one paragraph."
    result = described_class.insert(body, ad_block, placement: "after_paragraph:5")
    expect(result).to eq("Only one paragraph.\n\n#{ad_block}")
  end

  it "inserts at the top when placement is after_paragraph:0" do
    body = "First paragraph.\n\nSecond paragraph."
    result = described_class.insert(body, ad_block, placement: "after_paragraph:0")
    expect(result).to eq("#{ad_block}\n\nFirst paragraph.\n\nSecond paragraph.")
  end
end
