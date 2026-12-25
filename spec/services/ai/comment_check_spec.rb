require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Ai::CommentCheck, type: :service do
  let_it_be(:article_author) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:commenter) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article) { create(:article, user: article_author, with_tags: false, with_main_image: false) }
  let_it_be(:comment) do
    create(:comment, user: commenter, commentable: article, body_markdown: "Great post, thanks for sharing!")
  end
  let(:ai_client) { instance_double(Ai::Base) }

  before do
    allow(Ai::Base).to receive(:new).and_return(ai_client)
  end

  describe "#spam? with Gemini (default)" do
    it "returns true when the AI answers YES" do
      allow(ai_client).to receive(:call).and_return("YES")

      expect(described_class.new(comment).spam?).to be(true)
    end

    it "returns false when the AI answers NO" do
      allow(ai_client).to receive(:call).and_return("NO")

      expect(described_class.new(comment).spam?).to be(false)
    end
  end

  describe "#spam? with Jev selected" do
    before { enable_jev_for(:comment_spam_check) }

    it "sends the post and comment as structured state instead of calling Gemini" do
      requests = stub_jev(genuine_reply: 0.9)

      expect(described_class.new(comment).spam?).to be(false)
      expect(Ai::Base).not_to have_received(:new)
      expect(requests.first[:state]).to include(comment: comment.body_markdown)
      expect(requests.first[:state][:post]).to include(title: article.title)
    end

    it "flags a promotional link slipped into an on-topic reply" do
      stub_jev(inserted_link: 0.9, genuine_reply: 0.95)

      expect(described_class.new(comment).spam?).to be(true)
    end

    it "flags clear off-topic promotion" do
      stub_jev(off_context_promotion: 0.9, genuine_reply: 0.1)

      expect(described_class.new(comment).spam?).to be(true)
    end

    it "does not flag an advertisement-like signal on a genuine reply" do
      stub_jev(advertisement: 0.9, genuine_reply: 0.9)

      expect(described_class.new(comment).spam?).to be(false)
    end

    it "uses history only to confirm a comment that already looks spammy" do
      other_article = create(:article, user: article_author, with_tags: false, with_main_image: false)
      create(:comment, user: comment.user, commentable: other_article, body_markdown: "Buy cheap followers here")

      stub_jev(repetitive_promotion: 0.95, advertisement: 0.1)
      expect(described_class.new(comment).spam?).to be(false)

      stub_jev(repetitive_promotion: 0.95, advertisement: 0.6)
      expect(described_class.new(comment).spam?).to be(true)
    end
  end

  describe "#spam? with Gemini Decision selected" do
    before { enable_gemini_decision_for(:comment_spam_check) }

    it "evaluates structured comment spam signals via Gemini Decision without calling Ai::Base" do
      stub_gemini_decision(inserted_link: 0.9, genuine_reply: 0.95)

      expect(described_class.new(comment).spam?).to be(true)
      expect(Ai::Base).not_to have_received(:new)
    end

    it "re-checks the comment in isolation when the parent post triggers ProhibitedContentError" do
      client = instance_double(Ai::GeminiDecision::Client)
      allow(Ai::GeminiDecision::Client).to receive(:new).and_return(client)
      calls = []
      allow(client).to receive(:evaluate) do |state:, **_kwargs|
        calls << state
        raise Ai::Base::ProhibitedContentError, "prohibited_content" if state.key?(:post)

        Ai::TypeSafe::Result.new(
          "model" => "google/gemini-decision-1",
          "answers" => { "spam" => { "type" => "noul", "noul" => 0.1 } },
        )
      end

      expect(described_class.new(comment).spam?).to be(false)
      expect(calls.size).to eq(2)
      expect(calls.last).to eq(comment: comment.body_markdown)
    end
  end
end
