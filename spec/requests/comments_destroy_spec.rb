require "rails_helper"

RSpec.describe "CommentsDestroy" do
  let(:user) { create(:user) }
  let(:article) { create(:article, user_id: user.id) }

  before do
    sign_in user
  end

  describe "GET /:username/comment/:id_code/delete_confirm" do
    it "renders the confirmation message" do
      comment = create(:comment, user_id: user.id, commentable: article)
      get "#{comment.path}/delete_confirm"
      expect(response.body).to include("Are you sure you want to delete this comment")
    end
  end

  describe "DELETE /comments/:id" do
    context "when comment has no children" do
      it "destroys the comment and updates displayed_comments_count", :aggregate_failures do
        comment = create(:comment, user_id: user.id, commentable: article)
        expect(article.reload.displayed_comments_count).to eq(1)

        delete "/comments/#{comment.id}"

        expect(Comment.all.size).to eq(0)
        expect(article.reload.displayed_comments_count).to eq(0)
      end
    end

    context "when comment has children" do
      let(:parent_comment) { create(:comment, user_id: user.id, commentable: article) }
      let(:child_comment) do
        create(
          :comment,
          user_id: user.id,
          commentable: article,
          parent_id: parent_comment.id,
        )
      end

      before do
        parent_comment
        child_comment
        delete "/comments/#{parent_comment.id}"
      end

      it "marks the comment as deleted" do
        expect(Comment.first.deleted).to be(true)
      end

      it "renders [deleted]" do
        get parent_comment.path
        expect(response.body).to include "[deleted]"
      end

      it "keeps displayed_comments_count in sync while the parent renders as [deleted]" do
        expect(article.reload.displayed_comments_count).to eq(2)
      end
    end
  end

  describe "PATCH /comments/:comment_id/admin_delete" do
    it "soft-deletes a childless comment and updates displayed_comments_count", :aggregate_failures do
      admin = create(:user, :admin)
      comment = create(:comment, user_id: user.id, commentable: article)
      expect(article.reload.displayed_comments_count).to eq(1)

      sign_in admin
      patch comment_admin_delete_path(comment.id)

      expect(comment.reload.deleted).to be(true)
      expect(article.reload.displayed_comments_count).to eq(0)
    end
  end
end
