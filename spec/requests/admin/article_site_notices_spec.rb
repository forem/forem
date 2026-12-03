require "rails_helper"

RSpec.describe "/admin/content_manager/articles/:id/site_notice" do
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let(:notice_path) { site_notice_admin_article_path(article.id) }
  let(:article_path) { admin_article_path(article.id, anchor: "site-notice-admin") }
  let(:notice_attributes) do
    { message: "Please review the community guidelines.", placement: "body", link_url: "https://example.com/guidelines" }
  end

  context "when signed in as a site admin" do
    let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }

    before { sign_in admin }

    it "audits completed changes without retaining notice text or links" do
      Audit::Subscribe.listen(:moderator)
      patch notice_path, params: { article_notice: notice_attributes }
      patch notice_path, params: { article_notice: { message: "" } }
      patch notice_path, params: { article_notice: { placement: "discussion" } }
      delete notice_path
      delete notice_path

      entries = AuditLog.where(user: admin, category: AuditLog::MODERATOR_AUDIT_LOG_CATEGORY).order(:id)
      expect(entries.pluck(:data)).to eq(%w[create_site_notice update_site_notice remove_site_notice].map do |action|
        { "action" => action, "article_id" => article.id }
      end)
    ensure
      Audit::Subscribe.forget(:moderator)
    end

    it "can add, edit, move, and remove a notice without changing the post", :aggregate_failures do
      original_body = article.body_markdown
      get admin_article_path(article.id)
      form = Nokogiri::HTML(response.body).at_css("#site-notice-admin")
      expect(form.at_css("form[action='#{notice_path}']")).to be_present
      expect(form.at_css("#site-notice-placement-body[checked]")).to be_present
      expect(form.css("form").size).to eq(1)

      expect do
        patch notice_path, params: { article_notice: notice_attributes }
      end.to change(ArticleNotice, :count).by(1)
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(article_path)
      notice = article.reload.site_notice
      expect(notice).to have_attributes(notice_attributes)

      follow_redirect!
      form = Nokogiri::HTML(response.body).at_css("#site-notice-admin")
      expect(form.at_css("#site-notice-message").text.strip).to eq(notice.message)
      expect(form.css("form").size).to eq(2)

      changes = { message: "Please keep the discussion constructive.", placement: "discussion", link_url: "" }
      expect do
        patch notice_path, params: { article_notice: changes }
      end.not_to change(ArticleNotice, :count)
      expect(response).to redirect_to(article_path)
      expect(notice.reload).to have_attributes(message: changes[:message], placement: "discussion")
      expect(notice.link_url).to be_blank

      expect { delete notice_path }.to change(ArticleNotice, :count).by(-1)
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(article_path)
      expect(article.reload.body_markdown).to eq(original_body)
    end

    it "keeps invalid inputs, reports errors, and leaves the saved notice alone", :aggregate_failures do
      notice = article.create_site_notice!(notice_attributes)
      invalid_notice = { message: "Revised message.", placement: "discussion", link_url: "not a URL" }
      patch notice_path, params: { article_notice: invalid_notice }

      expect(response).to have_http_status(:unprocessable_entity)
      form = Nokogiri::HTML(response.body).at_css("#site-notice-admin")
      expect(form.at_css("#site-notice-message").text.strip).to eq(invalid_notice[:message])
      expect(form.at_css("#site-notice-link[aria-invalid='true']")["value"]).to eq(invalid_notice[:link_url])
      expect(form.at_css("#site-notice-link-description .color-accent-danger").text).to be_present
      expect(form.at_css("#site-notice-placement-discussion[checked]")).to be_present
      expect(notice.reload).to have_attributes(notice_attributes)
    end

    it "rejects an overlong message and unsupported placement on create", :aggregate_failures do
      expect do
        patch notice_path, params: { article_notice: { message: "a" * 301, placement: "other" } }
      end.not_to change(ArticleNotice, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      form = Nokogiri::HTML(response.body).at_css("#site-notice-admin")
      expect(form.at_css("#site-notice-message[aria-invalid='true']").text.strip.length).to eq(301)
      expect(form.at_css("#site-notice-placement-error").text).to be_present
    end

    context "when the article is a draft", :proper_status do
      let(:article) { create(:unpublished_article, user: author) }

      it "does not show the controls or allow a notice to be saved", :aggregate_failures do
        get admin_article_path(article.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include('id="site-notice-admin"')

        expect do
          patch notice_path, params: { article_notice: notice_attributes }
        end.not_to change(ArticleNotice, :count)
        expect(response).to have_http_status(:not_found)
      end
    end

    context "when the article is scheduled", :proper_status do
      before { article.update_columns(published: true, published_at: 1.day.from_now) }

      it "does not allow a notice to be saved before publication", :aggregate_failures do
        expect { patch notice_path, params: { article_notice: notice_attributes } }.not_to change(ArticleNotice, :count)
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  context "when the article author has article admin access", :proper_status do
    before do
      author.add_role(:single_resource_admin, Article)
      sign_in author
    end

    it "hides the notice controls and blocks saving or removing a notice", :aggregate_failures do
      notice = article.create_site_notice!(notice_attributes)
      get admin_article_path(article.id)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('id="site-notice-admin"')

      patch notice_path, params: { article_notice: { message: "Changed notice" } }
      expect(response).to have_http_status(:not_found)
      expect(notice.reload).to have_attributes(notice_attributes)

      expect { delete notice_path }.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end
  end

  context "when the article author has no admin access", :proper_status do
    before { sign_in author }

    it "blocks saving a notice", :aggregate_failures do
      expect { patch notice_path, params: { article_notice: notice_attributes } }.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end
  end
end
