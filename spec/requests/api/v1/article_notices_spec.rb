require "rails_helper"

RSpec.describe "Api::V1::ArticleNotices" do
  let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:author) { create(:user, :without_profile, profile_image: nil) }
  let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
  let(:admin_secret) { create(:api_secret, user: admin) }
  let(:admin_headers) { v1_headers.merge("api-key" => admin_secret.secret, "Content-Type" => "application/json") }
  let(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }

  describe "GET /api/articles/:article_id/notices" do
    it "returns an empty array without querying article_notices when article_notices_count is zero",
       :aggregate_failures do
      queries = []
      collect_queries = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "article_notices"') }

      ActiveSupport::Notifications.subscribed(collect_queries, "sql.active_record") do
        get "/api/articles/#{article.id}/notices", headers: v1_headers
      end

      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
      expect(response.parsed_body).to eq([])
      expect(queries).to be_empty
    end

    it "returns notices in display order and supports Fastly-safe filter by placement", :aggregate_failures do
      organization = create(:organization)
      org_notice = article.article_notices.create!(
        owner: organization, body_markdown: "Org notice.", placement: "body",
      )
      site_body = article.article_notices.create!(
        owner: nil, body_markdown: "Site **body** notice.", placement: "body",
      )
      site_discussion = article.article_notices.create!(
        owner: nil, body_markdown: "Site discussion notice.", placement: "discussion",
      )

      get "/api/articles/#{article.id}/notices", headers: v1_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([site_body.id, site_discussion.id, org_notice.id])
      expect(response.parsed_body.first).to include(
        "type_of" => "article_notice",
        "article_id" => article.id,
        "owner_type" => "site",
        "owner_id" => nil,
        "owner_name" => community_name,
        "placement" => "body",
        "body_markdown" => "Site **body** notice.",
      )
      expect(response.parsed_body.first["processed_html"]).to include("<strong>body</strong>")

      get "/api/articles/#{article.id}/notices", params: { filter: "discussion" }, headers: v1_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([site_discussion.id])

      get "/api/articles/#{article.id}/notices", params: { filter: "invalid" }, headers: v1_headers
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "returns 404 for unpublished, scheduled, missing, or out-of-range article IDs", :aggregate_failures do
      draft = create(:unpublished_article, user: author)
      draft.article_notices.create!(body_markdown: "Draft notice.", placement: "body")

      get "/api/articles/#{draft.id}/notices", headers: v1_headers
      expect(response).to have_http_status(:not_found)

      article.update_columns(published: true, published_at: 1.day.from_now)
      get "/api/articles/#{article.id}/notices", headers: v1_headers
      expect(response).to have_http_status(:not_found)

      get "/api/articles/999999999999999999999999999/notices", headers: v1_headers
      expect(response).to have_http_status(:not_found)
    end

    it "does not hijack GET /api/articles/:username/:slug when an article's slug is 'notices'" do
      profile_author = create(:user, profile_image: nil)
      notices_slug_article = create(
        :article, user: profile_author, slug: "notices", with_tags: false, with_main_image: false
      )

      get "/api/articles/#{profile_author.username}/notices", headers: v1_headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["type_of"]).to eq("article")
      expect(response.parsed_body["id"]).to eq(notices_slug_article.id)
    end
  end

  describe "GET /api/articles/:article_id/notices/:id" do
    it "returns a single notice scoped to the article and 404 for mismatched article IDs", :aggregate_failures do
      other_article = create(:article, user: author, with_tags: false, with_main_image: false)
      notice = article.article_notices.create!(body_markdown: "Hello.", placement: "body")

      get "/api/articles/#{article.id}/notices/#{notice.id}", headers: v1_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["id"]).to eq(notice.id)

      get "/api/articles/#{other_article.id}/notices/#{notice.id}", headers: v1_headers
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST, PATCH, and DELETE /api/articles/:article_id/notices" do
    it "allows site admins to create, update, and delete multiple site notices with audit logging and no-store headers",
       :aggregate_failures do
      Audit::Subscribe.listen(:admin_api)

      create_payload = {
        article_notice: { body_markdown: "Check [docs](https://example.com).", placement: "body" }
      }
      post "/api/articles/#{article.id}/notices", params: create_payload.to_json, headers: admin_headers

      expect(response).to have_http_status(:created)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Surrogate-Control"]).to include("no-store")
      created_id = response.parsed_body["id"]
      expect(response.parsed_body["owner_type"]).to eq("site")
      expect(response.parsed_body["processed_html"]).to include('href="https://example.com"')
      expect(article.reload.article_notices_count).to eq(1)

      patch "/api/articles/#{article.id}/notices/#{created_id}",
            params: { article_notice: { body_markdown: "Updated *guidance*.", placement: "discussion" } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["placement"]).to eq("discussion")
      expect(response.parsed_body["processed_html"]).to include("<em>guidance</em>")

      delete "/api/articles/#{article.id}/notices/#{created_id}", headers: admin_headers
      expect(response).to have_http_status(:no_content)
      expect(article.reload.article_notices_count).to eq(0)

      entries = AuditLog.where(user: admin, category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY).order(:id)
      expect(entries.pluck(:data)).to eq(
        %w[api_create_site_notice api_update_site_notice api_remove_site_notice].map do |action|
          { "action" => action, "article_id" => article.id, "article_notice_id" => created_id }
        end,
      )
    ensure
      Audit::Subscribe.forget(:admin_api)
    end

    it "returns 401 for unauthenticated, non-admin, single_resource_admin, and suspended actors without draft leaks",
       :aggregate_failures do
      draft = create(:unpublished_article, user: author)
      author_secret = create(:api_secret, user: author)
      single_admin = create(:user, :without_profile, profile_image: nil)
      single_admin.add_role(:single_resource_admin, Article)
      single_secret = create(:api_secret, user: single_admin)
      suspended_admin = create(:user, :admin, :without_profile, profile_image: nil)
      suspended_admin.add_role(:suspended)
      suspended_secret = create(:api_secret, user: suspended_admin)

      payload = { article_notice: { body_markdown: "Notice.", placement: "body" } }.to_json

      [nil, author_secret.secret, single_secret.secret, suspended_secret.secret].each do |key|
        headers = v1_headers.merge("Content-Type" => "application/json")
        headers["api-key"] = key if key

        post "/api/articles/#{draft.id}/notices", params: payload, headers: headers
        expect(response).to have_http_status(:unauthorized)

        post "/api/articles/99999999/notices", params: payload, headers: headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    it "hardens against owner spoofing, malformed payloads, images, embeds, and ineligible articles",
       :aggregate_failures do
      organization = create(:organization)

      # Owner spoofing rejected explicitly (never silently downgraded to site attribution)
      post "/api/articles/#{article.id}/notices",
           params: {
             article_notice: {
               body_markdown: "Hello.",
               placement: "body",
               owner_type: "Organization",
               owner_id: organization.id
             }
           }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(article.reload.article_notices_count).to eq(0)

      # Non-object article_notice payload
      post "/api/articles/#{article.id}/notices",
           params: { article_notice: "not-an-object" }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)

      # Non-string field types
      post "/api/articles/#{article.id}/notices",
           params: { article_notice: { body_markdown: ["array"], placement: "body" } }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)

      # Images / embeds / XSS rejected
      post "/api/articles/#{article.id}/notices",
           params: { article_notice: { body_markdown: "![x](https://example.com/x.png)", placement: "body" } }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["errors"]["body_markdown"]).to be_present

      # Draft article returns 422 for site admin
      draft = create(:unpublished_article, user: author)
      post "/api/articles/#{draft.id}/notices",
           params: { article_notice: { body_markdown: "Draft notice.", placement: "body" } }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)

      # Empty update payload rejected
      notice = article.article_notices.create!(body_markdown: "Valid.", placement: "body")
      patch "/api/articles/#{article.id}/notices/#{notice.id}",
            params: { article_notice: {} }.to_json,
            headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "prevents updating or deleting non-site-owned notices via API", :aggregate_failures do
      organization = create(:organization)
      org_notice = article.article_notices.create!(
        owner: organization, body_markdown: "Org notice.", placement: "body",
      )

      patch "/api/articles/#{article.id}/notices/#{org_notice.id}",
            params: { article_notice: { body_markdown: "Overwrite." } }.to_json,
            headers: admin_headers
      expect(response).to have_http_status(:unauthorized)
      expect(org_notice.reload.body_markdown).to eq("Org notice.")

      delete "/api/articles/#{article.id}/notices/#{org_notice.id}", headers: admin_headers
      expect(response).to have_http_status(:unauthorized)
      expect(ArticleNotice.exists?(org_notice.id)).to be(true)
    end

    it "supports flat JSON payloads, PUT updates, and deleting stale notices on unpublished posts",
       :aggregate_failures do
      post "/api/articles/#{article.id}/notices",
           params: { body_markdown: "Flat payload notice.", placement: "body" }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:created)
      notice_id = response.parsed_body["id"]

      put "/api/articles/#{article.id}/notices/#{notice_id}",
          params: { body_markdown: "Updated via PUT.", placement: "discussion" }.to_json,
          headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["placement"]).to eq("discussion")

      article.update_columns(published: false)
      delete "/api/articles/#{article.id}/notices/#{notice_id}", headers: admin_headers
      expect(response).to have_http_status(:no_content)
      expect(article.reload.article_notices_count).to eq(0)
    end
  end
end
