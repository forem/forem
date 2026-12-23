require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "CommentsDestroy" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

  before do
    sign_in user
  end

  describe "GET /:username/comment/:id_code/delete_confirm" do
    it "renders the confirmation message" do
      comment = create(:comment, user: user, commentable: article)
      get "#{comment.path}/delete_confirm"
      expect(response.body).to include("Are you sure you want to delete this comment")
    end
  end

  describe "DELETE /comments/:id" do
    context "when comment has no children" do
      it "destroys the comment and updates displayed_comments_count", :aggregate_failures do
        comment = create(:comment, user: user, commentable: article)
        expect(article.reload.displayed_comments_count).to eq(1)

        delete "/comments/#{comment.id}"

        expect(Comment.all.size).to eq(0)
        expect(article.reload.displayed_comments_count).to eq(0)
      end
    end

    context "when comment has children" do
      let(:parent_comment) { create(:comment, user: user, commentable: article) }
      let(:child_comment) do
        create(
          :comment,
          user: user,
          commentable: article,
          parent_id: parent_comment.id,
        )
      end

      it "marks the comment as deleted, renders [deleted], and keeps displayed_comments_count in sync",
         :aggregate_failures do
        parent_comment
        child_comment
        delete "/comments/#{parent_comment.id}"

        expect(Comment.first.deleted).to be(true)
        expect(article.reload.displayed_comments_count).to eq(2)

        get parent_comment.path
        expect(response.body).to include "[deleted]"
      end
    end
  end

  describe "PATCH /comments/:comment_id/admin_delete" do
    it "soft-deletes a childless comment and updates displayed_comments_count", :aggregate_failures do
      admin = create(:user, :admin, :without_profile, profile_image: nil)
      comment = create(:comment, user: user, commentable: article)
      expect(article.reload.displayed_comments_count).to eq(1)

      sign_in admin
      patch comment_admin_delete_path(comment.id)

      expect(comment.reload.deleted).to be(true)
      expect(article.reload.displayed_comments_count).to eq(0)
    end
  end
end
