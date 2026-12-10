require "rails_helper"

RSpec.describe "/admin/content_manager/articles/:id/site_notices" do
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let(:notices_path) { site_notices_admin_article_path(article.id) }
  let(:article_path) { admin_article_path(article.id, anchor: "site-notice-admin") }
  let(:notice_attributes) do
    { body_markdown: "Please review the [community guidelines](https://example.com/guidelines).", placement: "body" }
  end

  context "when signed in as a site admin" do
    let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }

    before { sign_in admin }

    it "audits completed creates, updates, and removals without retaining notice markdown" do
      Audit::Subscribe.listen(:moderator)
      post notices_path, params: { article_notice: notice_attributes }
      notice = article.article_notices.last
      notice_path = site_notice_admin_article_path(article.id, notice.id)

      patch notice_path, params: { article_notice: { body_markdown: "" } }
      patch notice_path, params: { article_notice: { placement: "discussion" } }
      delete notice_path
      delete notice_path

      entries = AuditLog.where(user: admin, category: AuditLog::MODERATOR_AUDIT_LOG_CATEGORY).order(:id)
      expect(entries.pluck(:data)).to eq(%w[create_site_notice update_site_notice remove_site_notice].map do |action|
        { "action" => action, "article_id" => article.id, "article_notice_id" => notice.id }
      end)
    ensure
      Audit::Subscribe.forget(:moderator)
    end

    it "can add multiple notices, edit, move, and remove them without changing the post", :aggregate_failures do
      original_body = article.body_markdown
      get admin_article_path(article.id)
      section = Nokogiri::HTML(response.body).at_css("#site-notice-admin")
      expect(section.at_css("form[action='#{notices_path}']")).to be_present
      expect(section.at_css("#site-notice-new-placement-body[checked]")).to be_present

      expect do
        post notices_path, params: { article_notice: notice_attributes }
      end.to change(ArticleNotice, :count).by(1)
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(article_path)

      first_notice = article.article_notices.last
      expect(first_notice).to have_attributes(notice_attributes)
      expect(first_notice).to be_site_owned
      expect(article.reload.article_notices_count).to eq(1)

      expect do
        post notices_path, params: { article_notice: { body_markdown: "Stay on topic.", placement: "discussion" } }
      end.to change(ArticleNotice, :count).by(1)
      expect(article.reload.article_notices_count).to eq(2)

      follow_redirect!
      section = Nokogiri::HTML(response.body).at_css("#site-notice-admin")
      expect(section.at_css("#site-notice-#{first_notice.id}-body-markdown").text.strip)
        .to eq(first_notice.body_markdown)

      first_path = site_notice_admin_article_path(article.id, first_notice.id)
      changes = { body_markdown: "Please keep the **discussion** constructive.", placement: "discussion" }
      expect do
        patch first_path, params: { article_notice: changes }
      end.not_to change(ArticleNotice, :count)
      expect(response).to redirect_to(article_path)
      expect(first_notice.reload).to have_attributes(changes)
      expect(first_notice.processed_html).to include("<strong>discussion</strong>")

      expect { delete first_path }.to change(ArticleNotice, :count).by(-1)
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(article_path)
      expect(article.reload.article_notices_count).to eq(1)
      expect(article.body_markdown).to eq(original_body)
    end

    it "keeps invalid inputs, reports errors, and leaves saved notices alone", :aggregate_failures do
      notice = article.article_notices.create!(notice_attributes)
      notice_path = site_notice_admin_article_path(article.id, notice.id)
      invalid_notice = { body_markdown: "Bad ![img](https://example.com/a.png)", placement: "discussion" }

      patch notice_path, params: { article_notice: invalid_notice }

      expect(response).to have_http_status(:unprocessable_entity)
      section = Nokogiri::HTML(response.body).at_css("#site-notice-admin")
      expect(section.at_css("#site-notice-#{notice.id}-body-markdown[aria-invalid='true']").text.strip)
        .to eq(invalid_notice[:body_markdown])
      expect(section.at_css("#site-notice-#{notice.id}-body-markdown-description .color-accent-danger").text)
        .to be_present
      expect(section.at_css("#site-notice-#{notice.id}-placement-discussion[checked]")).to be_present
      expect(notice.reload).to have_attributes(notice_attributes)

      # Tampered invalid placement also re-renders cleanly without missing translation errors
      patch notice_path, params: { article_notice: { body_markdown: "Revised.", placement: "other" } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(Nokogiri::HTML(response.body).at_css("#site-notice-#{notice.id}-placement-error").text).to be_present
      expect(notice.reload.placement).to eq("body")
    end

    it "rejects an overlong message, embeds, and unsupported placement on create", :aggregate_failures do
      expect do
        post notices_path, params: { article_notice: { body_markdown: "a" * 301, placement: "other" } }
      end.not_to change(ArticleNotice, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      section = Nokogiri::HTML(response.body).at_css("#site-notice-admin")
      expect(section.at_css("#site-notice-new-body-markdown[aria-invalid='true']").text.strip.length).to eq(301)
      expect(section.at_css("#site-notice-new-placement-error").text).to be_present
    end

    it "ignores mass-assigned owner attributes and always creates site-owned notices" do
      organization = create(:organization)
      post notices_path, params: {
        article_notice: notice_attributes.merge(owner_type: "Organization", owner_id: organization.id)
      }

      expect(response).to have_http_status(:see_other)
      expect(article.article_notices.last).to be_site_owned
    end

    it "cannot update or remove a non-site-owned notice through site-notice controls", :proper_status do
      organization = create(:organization)
      org_notice = article.article_notices.create!(
        owner: organization, body_markdown: "Org notice.", placement: "body",
      )
      org_notice_path = site_notice_admin_article_path(article.id, org_notice.id)

      patch org_notice_path, params: { article_notice: { body_markdown: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(org_notice.reload.body_markdown).to eq("Org notice.")

      expect { delete org_notice_path }.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end

    context "when the article is a draft", :proper_status do
      let(:article) { create(:unpublished_article, user: author) }

      it "does not show controls when empty and blocks creating notices", :aggregate_failures do
        get admin_article_path(article.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include('id="site-notice-admin"')

        expect do
          post notices_path, params: { article_notice: notice_attributes }
        end.not_to change(ArticleNotice, :count)
        expect(response).to have_http_status(:not_found)
      end

      it "still lets a site admin remove a stale site notice from an unpublished post", :aggregate_failures do
        notice = article.article_notices.create!(notice_attributes)
        get admin_article_path(article.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('id="site-notice-admin"')
        expect(response.body).not_to include('id="site-notice-new-container"')

        expect { delete site_notice_admin_article_path(article.id, notice.id) }.to change(ArticleNotice, :count).by(-1)
        expect(response).to have_http_status(:see_other)
      end
    end

    context "when the article is scheduled", :proper_status do
      before { article.update_columns(published: true, published_at: 1.day.from_now) }

      it "does not allow creating notices before publication", :aggregate_failures do
        expect { post notices_path, params: { article_notice: notice_attributes } }.not_to change(ArticleNotice, :count)
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  context "when the article author has single_resource_admin access on Article", :proper_status do
    before do
      author.add_role(:single_resource_admin, Article)
      sign_in author
    end

    it "hides notice controls and blocks creating, updating, or removing notices", :aggregate_failures do
      notice = article.article_notices.create!(notice_attributes)
      notice_path = site_notice_admin_article_path(article.id, notice.id)

      get admin_article_path(article.id)
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('id="site-notice-admin"')

      post notices_path, params: { article_notice: notice_attributes }
      expect(response).to have_http_status(:not_found)

      patch notice_path, params: { article_notice: { body_markdown: "Changed notice" } }
      expect(response).to have_http_status(:not_found)
      expect(notice.reload).to have_attributes(notice_attributes)

      expect { delete notice_path }.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end
  end

  context "when the article author has no admin access", :proper_status do
    before { sign_in author }

    it "blocks creating a notice", :aggregate_failures do
      expect { post notices_path, params: { article_notice: notice_attributes } }.not_to change(ArticleNotice, :count)
      expect(response).to have_http_status(:not_found)
    end
  end
end
