require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Comment do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, user: user, commentable: article) }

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
end
