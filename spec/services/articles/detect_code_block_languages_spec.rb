require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::DetectCodeBlockLanguages, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:single_block_article, refind: true) do
    create(:published_article, user: author, title: "Code block article", tag_list: "",
                               body_markdown: "```\ndef hello\n  puts 'hi'\nend\n```")
  end
  let_it_be(:multi_block_article, refind: true) do
    create(:published_article, user: author, title: "Multi-block code article", tag_list: "",
                               body_markdown: "```\ndef hello\n  puts 'hi'\nend\n```\n\nText\n\n```\nconst x = 1;\n```")
  end

  let(:ai_client) { instance_double(Ai::Base) }
  let(:service) { described_class.new(article, ai_client: ai_client) }

  describe ".contains_unlabeled_code_blocks?" do
    it "returns true when a fenced code block has no language" do
      expect(described_class.contains_unlabeled_code_blocks?("```\nputs :hi\n```")).to be(true)
    end

    it "returns false when all fenced code blocks already have languages" do
      expect(described_class.contains_unlabeled_code_blocks?("```ruby\nputs :hi\n```")).to be(false)
    end
  end

  describe "#call" do
    let(:article) { single_block_article }

    before do
      allow(ai_client).to receive(:call).and_return('["ruby"]')
    end

    it "updates unlabeled code blocks with a supported language and refreshes processed_html", :aggregate_failures do
      expect(service.call).to be(true)

      article.reload
      expect(article.body_markdown).to include("```ruby")
      expect(article.processed_html).to include("highlight ruby")
    end

    it "normalizes aliases to supported highlighting tags" do
      allow(ai_client).to receive(:call).and_return('["js"]')

      service.call

      expect(article.reload.body_markdown).to include("```javascript")
    end

    it "falls back to plaintext when the AI response is not a supported highlighting choice" do
      allow(ai_client).to receive(:call).and_return('["totally-made-up"]')

      service.call

      expect(article.reload.body_markdown).to include("```plaintext")
    end

    it "updates multiple unlabeled code blocks in order", :aggregate_failures do
      article.update_column("body_markdown", "```\nputs :hi\n```\n\n```\nconst answer = 42;\n```")
      allow(ai_client).to receive(:call).and_return('["ruby", "javascript"]')

      service.call

      expect(article.reload.body_markdown).to include("```ruby\nputs :hi\n```")
      expect(article.body_markdown).to include("```javascript\nconst answer = 42;\n```")
    end

    it "does not change already-labeled code blocks" do
      article.update_column(:body_markdown, "```ruby\nputs 'hi'\n```")

      expect(service.call).to be(false)
      expect(ai_client).not_to have_received(:call)
    end

    it "uses the lite Gemini model by default" do
      stub_const("Ai::Base::DEFAULT_KEY", "fake-api-key")
      allow(Ai::Base).to receive(:new).and_return(ai_client)

      described_class.new(article).call

      expect(Ai::Base).to have_received(:new).with(
        model: Ai::Base::DEFAULT_LITE_MODEL,
        wrapper: an_instance_of(described_class),
        affected_content: article,
        affected_user: article.user,
      )
    end

    it "returns false without creating an AI client when Gemini is not configured" do
      stub_const("Ai::Base::DEFAULT_KEY", nil)
      allow(Ai::Base).to receive(:new)

      expect(described_class.new(article).call).to be(false)
      expect(Ai::Base).not_to have_received(:new)
    end
  end

  describe "#call with Jev selected" do
    let(:article) { multi_block_article }
    let(:service) { described_class.new(article) }

    before { enable_jev_for(:code_block_language_detection) }

    it "asks one Choice per unlabeled block, each block in its own state" do
      requests = stub_jev do |state|
        { language: state[:code].start_with?("def") ? ["ruby", 0.9] : ["javascript", 0.8] }
      end

      expect(service.call).to be(true)
      expect(requests.map { |request| request[:state][:code] }).to eq(["def hello\n  puts 'hi'\nend", "const x = 1;"])
      expect(requests.first[:questions][:language][:criteria]).to include("ruby" => "Ruby", "plaintext" => anything)
      expect(article.reload.body_markdown).to include("```ruby").and include("```javascript")
    end

    it "falls back to plaintext on low confidence" do
      stub_jev(language: ["ruby", 0.1])

      service.call

      expect(article.reload.body_markdown.scan("```plaintext").size).to eq(2)
    end

    it "offers every supported language as an option" do
      expect(described_class.language_criteria.keys).to match_array(described_class::SUPPORTED_LANGUAGE_TAGS)
    end

    it "leaves the article unchanged when the TypeSafe circuit breaker is open" do
      client = instance_double(Ai::TypeSafe::Client)
      allow(Ai::TypeSafe::Client).to receive(:new).and_return(client)
      allow(client).to receive(:evaluate).and_raise(Ai::TypeSafe::Client::CircuitOpenError, "open")

      expect { expect(service.call).to be(false) }.not_to(change { article.reload.body_markdown })
      expect(client).to have_received(:evaluate).once
    end
  end

  describe "#call with Gemini Decision selected" do
    let(:article) { multi_block_article }
    let(:service) { described_class.new(article) }

    before { enable_gemini_decision_for(:code_block_language_detection) }

    it "detects code block languages via Gemini Decision" do
      stub_gemini_decision do |state|
        { language: state[:code].start_with?("def") ? ["ruby", 0.9] : ["javascript", 0.8] }
      end

      expect(service.call).to be(true)
      expect(article.reload.body_markdown).to include("```ruby").and include("```javascript")
    end

    it "leaves the article unchanged when the Gemini Decision circuit breaker is open" do
      client = instance_double(Ai::GeminiDecision::Client)
      allow(Ai::GeminiDecision::Client).to receive(:new).and_return(client)
      allow(client).to receive(:evaluate).and_raise(Ai::GeminiDecision::Client::CircuitOpenError, "open")

      expect { expect(service.call).to be(false) }.not_to(change { article.reload.body_markdown })
      expect(client).to have_received(:evaluate).once
    end
  end

  describe ".language_criteria and language normalization" do
    it "exposes all 228 canonical Rouge tags and human-readable titles", :aggregate_failures do
      expect(described_class::SUPPORTED_LANGUAGE_TAGS.size).to eq(228)
      expect(described_class::SUPPORTED_LANGUAGE_TAGS).to eq(described_class::SUPPORTED_LANGUAGE_TAGS.uniq.sort)
      expect(described_class.language_criteria["ruby"]).to eq("Ruby")
      expect(described_class.language_criteria["javascript"]).to eq("JavaScript")
      expect(described_class.language_criteria["cpp"]).to eq("C++")
      expect(described_class.language_criteria["plaintext"]).to eq(
        "Plain text, console output, or no specific language",
      )
    end

    it "normalizes fence info strings, markdown fences, aliases, and unknown hints", :aggregate_failures do
      instance = described_class.new(Article.new, ai_client: ai_client)
      expect(instance.__send__(:normalize_language, "```ts\n")).to eq("typescript")
      expect(instance.__send__(:normalize_language, "  Py  ")).to eq("python")
      expect(instance.__send__(:normalize_language, "sh extra_arg")).to eq("shell")
      expect(instance.__send__(:normalize_language, "unknown_lang")).to eq("plaintext")
      expect(instance.__send__(:normalize_language, nil)).to eq("plaintext")
      expect(instance.__send__(:normalize_language, "")).to eq("plaintext")
    end
  end
end
