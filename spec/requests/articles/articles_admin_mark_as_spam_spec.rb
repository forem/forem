require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "ArticlesAdminMarkAsSpam" do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end
  let_it_be(:article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let_it_be(:super_admin, refind: true) do
    create(:user, :super_admin, :without_profile, profile_image: nil)
  end

  describe "PATCH /articles/:id/admin_mark_as_spam" do
    context "when signed in as an admin" do
      before { sign_in super_admin }

      it "unpublishes a frontmatter article, marks it as spam, audits, notes the author, and removes notifications",
         :aggregate_failures do
        create(:notification, user: super_admin, notifiable: article, action: "Published")
        Audit::Subscribe.listen(:moderator)

        expect do
          patch "/articles/#{article.id}/admin_mark_as_spam", params: { id: article.id, title: "unrelated" }
        end.to change { Note.where(noteable: author, reason: "mark_article_as_spam").count }.by(1)
          .and change(Notification, :count).by(-1)

        expect(response).to have_http_status(:ok)
        article.reload
        expect(article.published).to be false
        expect(article.body_markdown).to include("published: false")
        expect(article).to be_marked_as_spam
        expect(article.skip_indexing_reason).to eq("marked_as_spam")

        log = AuditLog.find_by(slug: "admin_mark_as_spam")
        expect(log.data).to eq("controller" => "articles", "action" => "admin_mark_as_spam", "article_id" => article.id)
      ensure
        Audit::Subscribe.forget(:moderator)
      end

      it "unpublishes an article written without frontmatter" do
        article.update_column(:body_markdown, "Buy now")

        patch "/articles/#{article.id}/admin_mark_as_spam", params: { id: article.id }

        article.reload
        expect(article.published).to be false
        expect(article).to be_marked_as_spam
      end
    end

    it "is not allowed for the author" do
      sign_in author

      expect do
        patch "/articles/#{article.id}/admin_mark_as_spam", params: { id: article.id }
      end.to raise_error(Pundit::NotAuthorizedError)
      expect(article.reload).not_to be_marked_as_spam
    end
  end

  describe "PATCH /articles/:id/admin_unmark_as_spam" do
    before { Articles::MarkAsSpam.call(super_admin, article) }

    it "removes the spam mark and leaves the article unpublished" do
      sign_in super_admin

      patch "/articles/#{article.id}/admin_unmark_as_spam", params: { id: article.id }

      expect(response).to have_http_status(:ok)
      article.reload
      expect(article).not_to be_marked_as_spam
      expect(article.published).to be false
    end

    it "is not allowed for the author" do
      sign_in author

      expect do
        patch "/articles/#{article.id}/admin_unmark_as_spam", params: { id: article.id }
      end.to raise_error(Pundit::NotAuthorizedError)
      expect(article.reload).to be_marked_as_spam
    end
  end

  describe "re-publishing a spam-marked article" do
    before do
      article.update_column(:body_markdown, "Buy now")
      Articles::MarkAsSpam.call(super_admin, Article.find(article.id))
      sign_in author
    end

    it "is rejected from the editor" do
      expect(article.reload).to be_marked_as_spam

      put "/articles/#{article.id}", params: { article: { published: true }, format: :json }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(article.reload.published).to be false
    end

    it "is allowed again once a moderator removes the spam mark" do
      article.reload.update!(marked_as_spam_at: nil)

      put "/articles/#{article.id}", params: { article: { published: true }, format: :json }

      expect(response).to have_http_status(:ok)
      expect(article.reload.published).to be true
    end
  end

  describe "unpublished preview page moderation button" do
    before { Articles::MarkAsSpam.call(super_admin, article) }

    it "shows the mod actions button only to admins on the unpublished preview page", :aggregate_failures do
      preview_path = article.reload.current_state_path

      get preview_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("mod-actions-menu-btn")

      sign_in author
      get preview_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("mod-actions-menu-btn")

      sign_out author
      sign_in super_admin
      get preview_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("mod-actions-menu-btn")
    end
  end
end
