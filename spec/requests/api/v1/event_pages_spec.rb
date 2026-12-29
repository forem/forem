require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::EventPages" do
  let_it_be(:super_admin) do
    RequestStore.clear!
    create(:user, :super_admin, :without_profile, profile_image: nil)
  end
  let_it_be(:admin_api_secret) { create(:api_secret, user: super_admin) }
  let_it_be(:regular_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user_api_secret) { create(:api_secret, user: regular_user) }
  let_it_be(:restricted_baseline_admin) do
    create(:user, :without_profile, profile_image: nil).tap do |u|
      u.add_role(:single_resource_admin, Event)
      SubPermissions.update_grant(
        user: u,
        resource_type: "Event",
        sub_permissions: SubPermissions.build(allow: []),
      )
    end
  end
  let_it_be(:restricted_baseline_secret) { create(:api_secret, user: restricted_baseline_admin) }
  let_it_be(:published_event, refind: true) do
    create(:event, published: true, event_name_slug: "summit", event_variation_slug: "2026", title: "Summit 2026")
  end
  let_it_be(:draft_event, refind: true) do
    create(:event, published: false, event_name_slug: "draft-summit", event_variation_slug: "2026", title: "Draft")
  end

  let(:v1_accept) { "application/vnd.forem.api-v1+json" }
  let(:admin_headers) { api_headers_for_secret(admin_api_secret) }
  let(:user_headers) { api_headers_for_secret(user_api_secret) }
  let(:restricted_headers) { api_headers_for_secret(restricted_baseline_secret) }

  def api_headers_for_secret(api_secret)
    {
      "Accept" => v1_accept,
      "api-key" => api_secret.secret,
      "Content-Type" => "application/json"
    }
  end

  def api_headers_for(user)
    api_headers_for_secret(create(:api_secret, user: user))
  end

  def restricted_event_admin(*clauses)
    create(:user, :without_profile, profile_image: nil).tap do |u|
      u.add_role(:single_resource_admin, Event)
      SubPermissions.update_grant(
        user: u,
        resource_type: "Event",
        sub_permissions: SubPermissions.build(allow: clauses),
      )
    end
  end

  describe "GET /api/events/:event_id/pages and /pages/:id" do
    let!(:markdown_page) do
      create(:page, event: published_event, slug: published_event.page_slug_for("schedule"), title: "Schedule")
    end
    let!(:embed_page) do
      create(
        :page,
        event: published_event,
        slug: published_event.embed_page_slug_for("widget"),
        title: "Widget",
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<div>Widget</div>",
      )
    end

    it "shows public markdown pages only to guests and exposes embeds and draft event pages to Event admins",
       :aggregate_failures do
      get "/api/events/#{published_event.id}/pages", headers: { "Accept" => v1_accept }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([markdown_page.id])

      get "/api/events/#{published_event.id}/pages", params: { kind: "embed" }, headers: { "Accept" => v1_accept }
      expect(response).to have_http_status(:unauthorized)

      get "/api/events/#{published_event.id}/pages/#{embed_page.id}", headers: { "Accept" => v1_accept }
      expect(response).to have_http_status(:not_found)

      get "/api/events/#{draft_event.id}/pages", headers: { "Accept" => v1_accept }
      expect(response).to have_http_status(:not_found)

      get "/api/events/#{published_event.id}/pages", params: { kind: "embed" }, headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body.first).to include(
        "id" => embed_page.id,
        "is_embed" => true,
        "slug_suffix" => "widget",
      )

      get "/api/events/#{published_event.id}/pages", params: { kind: "all" }, headers: admin_headers
      expect(response.parsed_body.pluck("id")).to eq([markdown_page.id, embed_page.id])

      get "/api/events/#{published_event.id}/pages/#{embed_page.id}", headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["id"]).to eq(embed_page.id)
    end
  end

  describe "CRUD, showcase, embed_html, reorder, and preview with sub-permissions" do
    before { Audit::Subscribe.listen :admin_api }
    after { Audit::Subscribe.forget :admin_api }

    it "blocks regular users from creating, updating, deleting, reordering, or previewing pages",
       :aggregate_failures do
      page = create(:page, event: published_event, slug: published_event.page_slug_for("info"), title: "Info")

      post "/api/events/#{published_event.id}/pages",
           params: { page: { title: "FAQ", slug_suffix: "faq", body_markdown: "Hi" } }.to_json,
           headers: user_headers
      expect(response).to have_http_status(:unauthorized)

      patch "/api/events/#{published_event.id}/pages/#{page.id}",
            params: { page: { title: "Hacked" } }.to_json,
            headers: user_headers
      expect(response).to have_http_status(:unauthorized)

      delete "/api/events/#{published_event.id}/pages/#{page.id}", headers: user_headers
      expect(response).to have_http_status(:unauthorized)

      patch "/api/events/#{published_event.id}/pages/#{page.id}/reorder",
            params: { direction: "up" }.to_json,
            headers: user_headers
      expect(response).to have_http_status(:unauthorized)

      post "/api/events/#{published_event.id}/pages/preview",
           params: { body_markdown: "Hi" }.to_json,
           headers: user_headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "allows restricted baseline admins to manage markdown/showcase pages on draft events", :aggregate_failures do
      post "/api/events/#{draft_event.id}/pages",
           params: { kind: "showcase", page: { title: "Welcome", body_markdown: "# Welcome" } }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:created)
      showcase = response.parsed_body
      expect(showcase["is_showcase"]).to be(true)
      expect(showcase["slug"]).to eq(draft_event.page_slug_for("readme"))

      post "/api/events/#{draft_event.id}/pages",
           params: { page: { title: "First", slug_suffix: "first", body_markdown: "One" } }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:created)
      first_id = response.parsed_body["id"]

      post "/api/events/#{draft_event.id}/pages",
           params: { page: { title: "Second", slug_suffix: "second", body_markdown: "Two" } }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:created)
      second_id = response.parsed_body["id"]

      patch "/api/events/#{draft_event.id}/pages/#{first_id}",
            params: { page: { title: "First Updated" } }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["title"]).to eq("First Updated")
      expect(response.parsed_body["slug_suffix"]).to eq("first")

      patch "/api/events/#{draft_event.id}/pages/#{second_id}/reorder",
            params: { direction: "up" }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([showcase["id"], second_id, first_id])

      post "/api/events/#{draft_event.id}/pages/preview",
           params: { body_markdown: "## Preview Heading" }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["processed_html"]).to include("Preview Heading")

      delete "/api/events/#{draft_event.id}/pages/#{first_id}", headers: restricted_headers
      expect(response).to have_http_status(:no_content)
      expect(AuditLog.last.slug).to eq("api_event_page_destroy")
    end

    it "enforces publish for published-event pages and manage_embed_pages for embed_html pages",
       :aggregate_failures do
      pub_page = create(:page, event: published_event, slug: published_event.page_slug_for("rules"), title: "Rules")

      # Published event markdown mutations require publish
      post "/api/events/#{published_event.id}/pages",
           params: { page: { title: "New", slug_suffix: "new", body_markdown: "Body" } }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to include(SubPermissions.clause_label("Event", "publish"))

      patch "/api/events/#{published_event.id}/pages/#{pub_page.id}",
            params: { page: { title: "Changed" } }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:forbidden)

      delete "/api/events/#{published_event.id}/pages/#{pub_page.id}", headers: restricted_headers
      expect(response).to have_http_status(:forbidden)

      patch "/api/events/#{published_event.id}/pages/#{pub_page.id}/reorder",
            params: { direction: "up" }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:forbidden)

      # Embed HTML pages & preview require manage_embed_pages even on drafts
      post "/api/events/#{draft_event.id}/pages",
           params: {
             kind: "embed",
             page: { title: "Widget", slug_suffix: "widget", body_html: "<div>Hi</div>" }
           }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to include(SubPermissions.clause_label("Event", "manage_embed_pages"))

      post "/api/events/#{draft_event.id}/pages/preview",
           params: { body_html: "<div>Preview</div>" }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:forbidden)

      # With manage_embed_pages: allowed on draft, blocked on published without publish
      embed_headers = api_headers_for(restricted_event_admin("manage_embed_pages"))
      post "/api/events/#{draft_event.id}/pages",
           params: {
             kind: "embed",
             page: { title: "Widget", slug_suffix: "widget", body_html: "<div>Hi</div>" }
           }.to_json,
           headers: embed_headers
      expect(response).to have_http_status(:created)
      embed_id = response.parsed_body["id"]

      post "/api/events/#{draft_event.id}/pages/preview",
           params: { body_html: "<div>Preview</div>" }.to_json,
           headers: embed_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["wrapped_html"]).to include("Preview")

      post "/api/events/#{published_event.id}/pages",
           params: {
             kind: "embed",
             page: { title: "Live Widget", slug_suffix: "live-widget", body_html: "<div>Live</div>" }
           }.to_json,
           headers: embed_headers
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to include(SubPermissions.clause_label("Event", "publish"))

      delete "/api/events/#{draft_event.id}/pages/#{embed_id}", headers: embed_headers
      expect(response).to have_http_status(:no_content)
    end
  end
end
