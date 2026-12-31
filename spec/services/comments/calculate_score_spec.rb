require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Comments::CalculateScore, type: :service do
  let_it_be(:author) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:commenter, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, commentable: article, user: commenter) }

  before do
    allow(BlackBox).to receive(:comment_quality_score).and_return(7)
  end

  it "updates the score" do
    described_class.call(comment)
    comment.reload
    expect(comment.score).to be(7)
  end

  context "when comment is favorited" do
    let_it_be(:favoriter) { create(:user, :without_profile, profile_image: nil) }

    before do
      comment.update_columns(favorited_by_user_id: favoriter.id, favorited_at: Time.current)
    end

    it "applies +20 points and a 1.2x multiplier to base score" do
      # base score 7: (7 * 1.2).to_i + 20 = 8 + 20 = 28
      described_class.call(comment)
      expect(comment.reload.score).to eq(28)
    end

    it "applies boost correctly with different base scores" do
      # base score 10: (10 * 1.2).to_i + 20 = 12 + 20 = 32
      allow(BlackBox).to receive(:comment_quality_score).and_return(10)
      described_class.call(comment)
      expect(comment.reload.score).to eq(32)
    end

    it "applies boost when base score is zero" do
      # base score 0: (0 * 1.2).to_i + 20 = 20
      allow(BlackBox).to receive(:comment_quality_score).and_return(0)
      described_class.call(comment)
      expect(comment.reload.score).to eq(20)
    end

    it "applies boost on top of subscriber bonus" do
      allow(comment.user).to receive(:base_subscriber?).and_return(true)
      allow(Settings::UserExperience).to receive(:index_minimum_score).and_return(5)
      # base 7 + 5 subscriber = 12; (12 * 1.2).to_i + 20 = 14 + 20 = 34
      described_class.call(comment)
      expect(comment.reload.score).to eq(34)
    end
  end

  context "when adding spam role" do
    before do
      comment.user.add_role(:spam)
      comment.update_column(:updated_at, 1.day.ago)
    end

    it "updates the score and updated_at with a penalty if the user is a spammer", :aggregate_failures do
      described_class.call(comment)
      comment.reload
      expect(comment.score).to be(-493)
      expect(comment.updated_at).to be_within(1.minute).of(Time.current)
    end

    it "updates article displayed comments count" do
      other_comment = create(:comment, commentable: article, user: author)
      replier = create(:user, :without_profile, profile_image: nil)
      create(:comment, commentable: article, user: replier, parent: other_comment)
      described_class.call(comment)
      article.reload
      expect(article.comments_count).to eq(3)
      expect(article.displayed_comments_count).to eq(2)
    end
  end

  describe "ArticleActivity enqueue on score transitions" do
    it "enqueues a create event when score crosses from 0 to positive" do
      comment.update_columns(score: 0)
      allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)
      described_class.call(comment)
      expect(Articles::UpdateArticleActivityWorker)
        .to have_received(:perform_async)
        .with(article.id, "comment", "create", hash_including("iso"))
    end

    it "enqueues a destroy event when score drops from positive to non-positive" do
      comment.update_columns(score: 5)
      allow(BlackBox).to receive(:comment_quality_score).and_return(0)
      allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)
      described_class.call(comment)
      expect(Articles::UpdateArticleActivityWorker)
        .to have_received(:perform_async)
        .with(article.id, "comment", "destroy", hash_including("iso"))
    end

    it "does not enqueue when the positive/non-positive sign does not change" do
      comment.update_columns(score: 3)
      allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)
      described_class.call(comment)
      expect(Articles::UpdateArticleActivityWorker).not_to have_received(:perform_async)
    end
  end

  describe "embedding worker triggering" do
    before do
      allow(Comments::GenerateEmbeddingWorker).to receive(:perform_async)
    end

    it "enqueues embedding worker if score is >= 3 and semantic_embedding is nil" do
      comment.update_columns(score: 0, semantic_embedding: nil)
      allow(BlackBox).to receive(:comment_quality_score).and_return(3)
      described_class.call(comment)
      expect(Comments::GenerateEmbeddingWorker).to have_received(:perform_async).with(comment.id)
    end

    it "does not enqueue embedding worker if score is < 3" do
      comment.update_columns(score: 0, semantic_embedding: nil)
      allow(BlackBox).to receive(:comment_quality_score).and_return(2)
      described_class.call(comment)
      expect(Comments::GenerateEmbeddingWorker).not_to have_received(:perform_async)
    end

    it "does not enqueue embedding worker if embedding is already present" do
      comment.update_columns(score: 0, semantic_embedding: Array.new(768, 0.1))
      allow(BlackBox).to receive(:comment_quality_score).and_return(5)
      described_class.call(comment)
      expect(Comments::GenerateEmbeddingWorker).not_to have_received(:perform_async)
    end
  end
end
