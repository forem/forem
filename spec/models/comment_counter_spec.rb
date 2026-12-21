require "rails_helper"

RSpec.describe Comment do
  let(:user) { create(:user) }
  let(:article) { create(:article, user: user) }
  let!(:comment) { create(:comment, user: user, commentable: article) }

  describe "counter cache behavior" do
    it "decrements the commentable comments_count when a comment is destroyed" do
      expect do
        comment.destroy
      end.to change { article.reload.comments_count }.by(-1)
    end

    it "decrements when a comment is soft-deleted" do
      expect do
        comment.update!(deleted: true)
      end.to change { article.reload.comments_count }.by(-1)
    end

    it "increments back when a comment is restored" do
      comment.update!(deleted: true)

      expect do
        comment.update!(deleted: false)
      end.to change { article.reload.comments_count }.by(1)
    end

    it "ignores already deleted comments when destroyed" do
      comment.update!(deleted: true)

      expect do
        comment.destroy
      end.not_to change { article.reload.comments_count }
    end
  end

  describe "displayed_comments_count invalidation" do
    it "invalidates cached displayed_comments_count when a comment is created on an article" do
      fresh_article = create(:article, user: user)
      fresh_article.update_column(:displayed_comments_count, 0)

      create(:comment, user: user, commentable: fresh_article)

      expect(fresh_article.reload.displayed_comments_count).to be_nil
    end

    it "invalidates cached displayed_comments_count when a comment is soft-deleted or restored", :aggregate_failures do
      article.update_column(:displayed_comments_count, 1)
      comment.update!(deleted: true)
      expect(article.reload.displayed_comments_count).to be_nil

      article.update_column(:displayed_comments_count, 0)
      comment.update!(deleted: false)
      expect(article.reload.displayed_comments_count).to be_nil
    end

    it "invalidates cached displayed_comments_count when a comment is destroyed" do
      article.update_column(:displayed_comments_count, 1)

      comment.destroy

      expect(article.reload.displayed_comments_count).to be_nil
    end

    it "still triggers Article after_commit callbacks when a comment is destroyed", :aggregate_failures do
      collection = create(:collection, user: user)
      collection.update_column(:updated_at, 1.day.ago)
      article.update_columns(collection_id: collection.id, displayed_comments_count: 1)
      comment.reload

      expect do
        sidekiq_assert_enqueued_with(job: Articles::ScoreCalcWorker, args: [article.id]) do
          comment.destroy
        end
      end.to change { collection.reload.updated_at }

      expect(article.reload.displayed_comments_count).to be_nil
    end

    it "keeps cached displayed_comments_count intact on unrelated comment updates" do
      article.update_column(:displayed_comments_count, 1)

      comment.update!(body_markdown: "Updated comment body")

      expect(article.reload.displayed_comments_count).to eq(1)
    end
  end
end
