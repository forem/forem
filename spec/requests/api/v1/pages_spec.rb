require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::Pages" do
  before_all { RequestStore.clear! }

  let_it_be(:page, refind: true) { create(:page) }
  let_it_be(:admin_user, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:admin_api_secret, refind: true) { create(:api_secret, user: admin_user) }
  let_it_be(:regular_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:regular_api_secret, refind: true) { create(:api_secret, user: regular_user) }

  let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }

  def create(name, *traits, **options)
    if name == :user
      return super(:user, :without_profile, *traits, profile_image: nil, **options)
    elsif name == :api_secret && !options.key?(:user) && !options.key?(:user_id)
      options = options.merge(user: create(:user))
    end

    super
  end

  shared_context "when user is authorized" do
    let(:api_secret) { admin_api_secret }
    let(:user) { admin_user }
    let(:auth_header) { v1_headers.merge({ "api-key" => api_secret.secret }) }
  end

  context "when unauthenticated" do
    it "returns not found for missing page and unauthorized for write actions", :aggregate_failures do
      get api_page_path(1234), headers: v1_headers
      expect(response).to have_http_status(:not_found)

      post api_pages_path, params: { title: "Doesn't Matter" }.to_json, headers: v1_headers
      expect(response).to have_http_status(:unauthorized)

      put api_page_path(page.id), params: page.attributes.merge(title: "Doesn't Matter").to_json, headers: v1_headers
      expect(response).to have_http_status(:unauthorized)

      delete api_page_path(page.id), headers: v1_headers
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when authenticated but not authorized to edit pages" do
    let(:non_auth_header) { v1_headers.merge("api-key" => regular_api_secret.secret) }

    it "returns unauthorized from create, update, and destroy", :aggregate_failures do
      post api_pages_path, params: { title: "Also Doesn't Matter" }.to_json, headers: non_auth_header
      expect(response).to have_http_status(:unauthorized)

      put api_page_path(page.id), params: page.attributes.merge(title: "Doesn't Matter").to_json,
                                  headers: non_auth_header
      expect(response).to have_http_status(:unauthorized)

      delete api_page_path(page.id), headers: non_auth_header
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when authenticated and authorized" do
    include_context "when user is authorized"

    let(:post_params) do
      # Fixed title so find_by(title:) can never collide with the let!(:page)
      # record — Faker::Book.title draws from a small pool and duplicates.
      attributes_for(:page, title: "Api V1 Pages Spec Page")
    end
    let(:body_html) { "<div>hi, folks</div>" }
    let(:body_css) { "h1 {font-size: 120px}" }

    it "allows site admins to create hidden custom organization pages and restore their visibility" do
      organization = create(:organization)
      create(:page, organization: organization, position: 0)

      post api_pages_path,
           params: post_params.merge(organization_id: organization.id, position: 1,
                                     show_in_navigation: false).to_json, headers: auth_header

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["show_in_navigation"]).to be(false)
      custom_page = Page.find(response.parsed_body["id"])
      expect(custom_page.show_in_navigation?).to be(false)

      put api_page_path(custom_page), params: { show_in_navigation: true }.to_json, headers: auth_header

      expect(response).to have_http_status(:ok)
      expect(custom_page.reload.show_in_navigation?).to be(true)
    end

    it "allows site admins to filter and create event pages including optional readme showcase" do
      event = create(:event, event_name_slug: "api-conf", event_variation_slug: "2026")

      post api_pages_path,
           params: post_params.merge(
             event_id: event.id,
             slug: event.page_slug_for("readme"),
             position: 0,
           ).to_json,
           headers: auth_header

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["event_id"]).to eq(event.id)
      expect(event.main_page&.slug).to eq("events/api-conf/2026/readme")

      get api_pages_path, params: { event_id: event.id }, headers: v1_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("slug")).to eq(["events/api-conf/2026/readme"])
    end

    it "rejects non-embed event pages with invalid slug prefix or multiple suffix segments" do
      event = create(:event, event_name_slug: "api-conf-slug", event_variation_slug: "2026")

      post api_pages_path,
           params: post_params.merge(event_id: event.id, slug: "schedule").to_json,
           headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)

      post api_pages_path,
           params: post_params.merge(event_id: event.id, slug: "events/api-conf-slug/2026/a/b").to_json,
           headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "hides draft event pages from non-admins and allows admins to read them without caching",
       :aggregate_failures do
      draft_event = create(:event, :unpublished, event_name_slug: "secret-api-evt", event_variation_slug: "2026")
      draft_page = create(
        :page,
        event: draft_event,
        slug: draft_event.page_slug_for("notes"),
        title: "Secret Draft Notes",
        body_markdown: "Top secret draft body",
      )

      get api_pages_path, params: { event_id: draft_event.id }, headers: v1_headers
      expect(response.parsed_body).to eq([])

      get api_pages_path, headers: v1_headers
      expect(response.parsed_body.pluck("id")).not_to include(draft_page.id)

      get api_page_path(draft_page), headers: v1_headers
      expect(response).to have_http_status(:not_found)

      regular_headers = v1_headers.merge("api-key" => regular_api_secret.secret)
      get api_pages_path, params: { event_id: draft_event.id }, headers: regular_headers
      expect(response.parsed_body).to eq([])

      get api_page_path(draft_page), headers: regular_headers
      expect(response).to have_http_status(:not_found)

      get api_pages_path, params: { event_id: draft_event.id }, headers: auth_header
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([draft_page.id])
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")

      get api_page_path(draft_page), headers: auth_header
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["id"]).to eq(draft_page.id)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
    end

    it "keeps event embed_html pages hidden from GET /api/pages and GET /api/pages/:id" do
      event = create(:event, event_name_slug: "embed-api-evt", event_variation_slug: "2026")
      event_embed = create(
        :page,
        event: event,
        slug: event.embed_page_slug_for("widget"),
        title: "Event Widget",
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<div>Widget</div>",
      )

      get api_pages_path, params: { event_id: event.id }, headers: auth_header
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).not_to include(event_embed.id)

      get api_page_path(event_embed), headers: auth_header
      expect(response).to have_http_status(:not_found)
    end

    it "creates pages with markdown, body_html, both body_html and markdown, and body_css", :aggregate_failures do
      post api_pages_path, params: post_params.to_json, headers: auth_header
      expect(response).to have_http_status(:success)

      html_params = post_params.merge(title: "Html Page", slug: "html-page", body_html: body_html, body_markdown: "")
      post api_pages_path, params: html_params.to_json, headers: auth_header
      expect(Page.find_by(title: "Html Page").processed_html).to eq(body_html)

      both_params = post_params.merge(title: "Both Page", slug: "both-page", body_html: body_html,
                                      body_markdown: "other")
      post api_pages_path, params: both_params.to_json, headers: auth_header
      expect(Page.find_by(title: "Both Page").processed_html).to include("other")

      css_params = post_params.merge(title: "Css Page", slug: "css-page", template: "css",
                                     body_css: body_css, body_markdown: "")
      post api_pages_path, params: css_params.to_json, headers: auth_header
      expect(Page.find_by(title: "Css Page").body_css).to eq(body_css)
    end

    it "rejects page creation when no body content is provided and returns X-Error-Text", :aggregate_failures do
      invalid_params = post_params.merge(body_html: nil, body_markdown: nil)
      post api_pages_path, params: invalid_params.to_json, headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.headers["X-Error-Text"]).to be_present
      expect(Page.find_by(title: post_params[:title])).to be_nil

      invalid_css_params = post_params.merge(template: "css", body_html: nil, body_markdown: nil, body_css: nil)
      post api_pages_path, params: invalid_css_params.to_json, headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)
      expect(Page.find_by(title: post_params[:title])).to be_nil
    end

    it "updates title, body_html, body_markdown, and body_css, and rejects invalid updates", :aggregate_failures do
      put api_page_path(page), params: { show_in_navigation: false }.to_json, headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)
      expect(page.reload.show_in_navigation?).to be(true)

      put api_page_path(page.id), params: page.attributes.merge(title: "Brand New Title").to_json, headers: auth_header
      expect(response).to have_http_status(:success)
      expect(page.reload.title).to eq("Brand New Title")

      put api_page_path(page.id), params: page.attributes.merge(body_html: body_html, body_markdown: nil).to_json,
                                  headers: auth_header
      expect(response).to have_http_status(:success)
      expect(page.reload.processed_html).to eq(body_html)

      put api_page_path(page.id), params: page.attributes.merge(body_html: body_html, body_markdown: "other").to_json,
                                  headers: auth_header
      expect(response).to have_http_status(:success)
      expect(page.reload.processed_html).to include("other")

      invalid_params = page.attributes.merge(body_html: nil, body_markdown: nil)
      put api_page_path(page.id), params: invalid_params.to_json, headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.headers["X-Error-Text"]).to be_present

      css_update = page.attributes.merge(body_css: body_css, body_markdown: nil, template: "css")
      put api_page_path(page.id), params: css_update.to_json, headers: auth_header
      expect(response).to have_http_status(:success)
      expect(page.reload.body_css).to eq(body_css)
    end

    it "destroys a page and returns unprocessable_entity when destroy fails", :aggregate_failures do
      allow(Page).to receive(:find).with(page.id.to_s).and_return(page)
      allow(page).to receive(:destroy).and_return(false)
      delete api_page_path(page.id), headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)
      expect(Page).to exist(page.id)

      allow(page).to receive(:destroy).and_call_original
      delete api_page_path(page.id), headers: auth_header
      expect(response).to have_http_status(:success)
      expect(Page).not_to exist(page.id)
    end

    context "when providing a social image url" do
      let(:image_url) { "https://example.com/image.jpg" }
      let(:mocked_image_file) { Images::ProfileImageGenerator.call }
      # forced binary encoding to avoid encoding issues.
      let(:mocked_image_data) { mocked_image_file.read.force_encoding("BINARY") }

      before do
        stub_request(:get, image_url).to_return(body: mocked_image_data, headers: { "Content-Type" => "image/png" })
      end

      it "creates a page with a social image" do
        post_params[:social_image] = { url: image_url }
        post api_pages_path, params: post_params.to_json, headers: auth_header
        expect(response).to have_http_status(:success)

        page = Page.find_by(title: post_params[:title])
        expect(page.social_image).to be_present

        uploaded_image_data = page.social_image.read.force_encoding("BINARY")
        expect(uploaded_image_data).to eq(mocked_image_data)
      end
    end
  end

  it "retrieves all pages and renders the collection as json" do
    page
    get api_pages_path, headers: v1_headers
    expect(response).to have_http_status(:success)
    expect(response.parsed_body.size).to eq(1)
    expect(response.parsed_body.first.keys).to \
      match_array(%w[id title slug description is_top_level_path
                     landing_page body_html body_json body_markdown
                     processed_html social_image template subforem_id
                     page_template_id template_data redirect_to_url
                     organization_id event_id position show_in_navigation])
  end

  it "filters pages by organization_id ordered by position" do
    org = create(:organization)
    other_org = create(:organization)
    second_page = create(:page, organization: org, slug: "#{org.slug}/second", position: 2)
    first_page = create(:page, organization: org, slug: "#{org.slug}/readme", position: 0)
    create(:page, organization: other_org, slug: "#{other_org.slug}/readme", position: 0)

    get api_pages_path(organization_id: org.id), headers: v1_headers
    expect(response).to have_http_status(:success)
    expect(response.parsed_body.pluck("id")).to eq([first_page.id, second_page.id])
  end

  it "retrieves a page and renders it as json" do
    get api_page_path(page.id), headers: v1_headers
    expect(response).to have_http_status(:success)
    expect(response.parsed_body.keys).to \
      match_array(%w[id title slug description is_top_level_path
                     landing_page body_html body_json body_markdown
                     processed_html social_image template subforem_id
                     page_template_id template_data redirect_to_url
                     organization_id event_id position show_in_navigation])
  end

  context "when authenticated as an organization admin" do
    let_it_be(:org_admin, refind: true) { create(:user, :org_admin, :without_profile, profile_image: nil) }
    let_it_be(:organization, refind: true) { org_admin.organizations.first }
    let_it_be(:org_api_secret, refind: true) { create(:api_secret, user: org_admin) }
    let(:org_auth_header) { v1_headers.merge({ "api-key" => org_api_secret.secret }) }

    before do
      FeatureFlag.add(:org_readme)
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
    end

    after do
      FeatureFlag.disable(:org_readme, FeatureFlag::Actor[organization])
    end

    context "when org_readme feature flag is disabled" do
      before { FeatureFlag.disable(:org_readme, FeatureFlag::Actor[organization]) }

      it "returns unauthorized from create, update, and destroy", :aggregate_failures do
        post api_pages_path,
             params: { organization_id: organization.id, title: "Welcome", body_markdown: "# Hi" }.to_json,
             headers: org_auth_header
        expect(response).to have_http_status(:unauthorized)

        org_page = create(:page, organization: organization, slug: "#{organization.slug}/readme")

        put api_page_path(org_page.id),
            params: { title: "Updated" }.to_json,
            headers: org_auth_header
        expect(response).to have_http_status(:unauthorized)

        delete api_page_path(org_page.id), headers: org_auth_header
        expect(response).to have_http_status(:unauthorized)
      end
    end

    it "creates the first page as the readme Showcase page and enforces org page constraints", :aggregate_failures do
      expect do
        post api_pages_path,
             params: {
               organization_id: organization.id,
               title: "",
               body_markdown: "# Hello org",
               body_html: "<script>alert(1)</script>",
               is_top_level_path: true,
               landing_page: true,
               template: "contained"
             }.to_json,
             headers: org_auth_header
      end.to change(Page, :count).by(1)

      expect(response).to have_http_status(:ok)
      created_page = organization.pages.last
      expect(created_page).to have_attributes(
        slug: "#{organization.slug}/readme",
        title: I18n.t("views.organizations.showcase"),
        description: organization.summary.presence || organization.name,
        template: "full_within_layout",
        position: 0,
        is_top_level_path: false,
        landing_page: false,
        body_html: nil,
      )
      expect(created_page.processed_html).to include("Hello org")
    end

    context "when the organization already has a readme page" do
      let_it_be(:readme_page, refind: true) do
        create(:page, organization: organization, slug: "#{organization.slug}/readme",
                      template: "full_within_layout", position: 0)
      end

      it "manages visibility for custom pages while rejecting hiding the Showcase", :aggregate_failures do
        post api_pages_path,
             params: { organization_id: organization.id, title: "Talk", slug: "talk",
                       body_markdown: "# Talk", show_in_navigation: false }.to_json,
             headers: org_auth_header

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["show_in_navigation"]).to be(false)
        custom_page = organization.pages.find_by!(slug: "#{organization.slug}/talk")

        get api_page_path(custom_page), headers: v1_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["show_in_navigation"]).to be(false)

        get api_pages_path(organization_id: organization.id), headers: v1_headers
        expect(response.parsed_body.pluck("id")).to include(custom_page.id)

        put api_page_path(custom_page), params: { show_in_navigation: true }.to_json, headers: org_auth_header
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["show_in_navigation"]).to be(true)
        expect(custom_page.reload.show_in_navigation?).to be(true)

        put api_page_path(readme_page), params: { show_in_navigation: false }.to_json, headers: org_auth_header

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.headers["X-Error-Text"]).to include(I18n.t("models.page.navigation_showcase_required"))
        expect(readme_page.reload.show_in_navigation?).to be(true)
      end

      it "creates subsequent pages with valid slugs and rejects invalid slugs or wrong org prefixes",
         :aggregate_failures do
        post api_pages_path,
             params: {
               organization_id: organization.id,
               title: "About Us",
               slug: "about",
               body_markdown: "# About"
             }.to_json,
             headers: org_auth_header

        expect(response).to have_http_status(:ok)
        about_page = organization.pages.find_by(slug: "#{organization.slug}/about")
        expect(about_page).to be_present
        expect(about_page.position).to eq(1)

        post api_pages_path,
             params: {
               organization_id: organization.id,
               title: "Team",
               slug: "#{organization.slug}/team",
               body_markdown: "# Team",
               position: 5
             }.to_json,
             headers: org_auth_header

        expect(response).to have_http_status(:ok)
        team_page = organization.pages.find_by(slug: "#{organization.slug}/team")
        expect(team_page).to be_present
        expect(team_page.position).to eq(5)

        post api_pages_path,
             params: {
               organization_id: organization.id,
               title: "Invalid",
               slug: "!!!",
               body_markdown: "# Invalid"
             }.to_json,
             headers: org_auth_header
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.headers["X-Error-Text"]).to include("Slug suffix is required")

        post api_pages_path,
             params: {
               organization_id: organization.id,
               title: "Wrong Org Prefix",
               slug: "some-other-org/about",
               body_markdown: "# Invalid"
             }.to_json,
             headers: org_auth_header
        expect(response).to have_http_status(:unprocessable_entity)
      end

      it "updates readme and custom org pages and deletes an organization page", :aggregate_failures do
        put api_page_path(readme_page.id),
            params: {
              title: "Updated Showcase",
              slug: "custom-slug",
              position: 3,
              body_markdown: "# Updated markdown"
            }.to_json,
            headers: org_auth_header

        expect(response).to have_http_status(:ok)
        readme_page.reload
        expect(readme_page.title).to eq("Updated Showcase")
        expect(readme_page.slug).to eq("#{organization.slug}/readme")
        expect(readme_page.position).to eq(0)
        expect(readme_page.processed_html).to include("Updated markdown")

        custom_page = create(:page, organization: organization, slug: "#{organization.slug}/about",
                                    template: "full_within_layout", position: 1)

        put api_page_path(custom_page.id),
            params: {
              title: "Our Story",
              slug: "story",
              position: 2,
              body_markdown: "# Story"
            }.to_json,
            headers: org_auth_header

        expect(response).to have_http_status(:ok)
        custom_page.reload
        expect(custom_page.title).to eq("Our Story")
        expect(custom_page.slug).to eq("#{organization.slug}/story")
        expect(custom_page.position).to eq(2)

        expect do
          delete api_page_path(readme_page.id), headers: org_auth_header
        end.to change(Page, :count).by(-1)

        expect(response).to have_http_status(:ok)
      end
    end

    it "forbids creating, updating, or deleting pages for another organization or global pages" do
      other_org = create(:organization)
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[other_org])
      other_org_page = create(:page, organization: other_org, slug: "#{other_org.slug}/readme")

      post api_pages_path,
           params: { organization_id: other_org.id, title: "Nope", body_markdown: "# Nope" }.to_json,
           headers: org_auth_header
      expect(response).to have_http_status(:unauthorized)

      put api_page_path(other_org_page.id),
          params: { title: "Nope" }.to_json,
          headers: org_auth_header
      expect(response).to have_http_status(:unauthorized)

      put api_page_path(page.id),
          params: { title: "Nope" }.to_json,
          headers: org_auth_header
      expect(response).to have_http_status(:unauthorized)

      delete api_page_path(other_org_page.id), headers: org_auth_header
      expect(response).to have_http_status(:unauthorized)

      delete api_page_path(page.id), headers: org_auth_header
      expect(response).to have_http_status(:unauthorized)
    ensure
      FeatureFlag.disable(:org_readme, FeatureFlag::Actor[other_org])
    end

    it "previews an organization page with liquid tags and returns 422 on invalid liquid syntax",
       :aggregate_failures do
      expect do
        post preview_api_pages_path,
             params: {
               organization_id: organization.id,
               body_markdown: "# Welcome to #{organization.name}\n\n{% org_team #{organization.slug} %}"
             }.to_json,
             headers: org_auth_header
      end.not_to change(Page, :count)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["processed_html"]).to include("Welcome to #{organization.name}")
      expect(response.parsed_body["processed_html"]).to include("org-team")

      post preview_api_pages_path,
           params: {
             organization_id: organization.id,
             body_markdown: "{% org_lead_form invalid %}"
           }.to_json,
           headers: org_auth_header

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to be_present
    end

    it "forbids previewing a page without organization_id or for another organization" do
      other_org = create(:organization)
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[other_org])

      post preview_api_pages_path,
           params: { body_markdown: "# Global" }.to_json,
           headers: org_auth_header
      expect(response).to have_http_status(:unauthorized)

      post preview_api_pages_path,
           params: { organization_id: other_org.id, body_markdown: "# Other Org" }.to_json,
           headers: org_auth_header
      expect(response).to have_http_status(:unauthorized)
    ensure
      FeatureFlag.disable(:org_readme, FeatureFlag::Actor[other_org])
    end
  end

  describe "POST /api/pages/preview" do
    include_context "when user is authorized"

    it "renders markdown preview for a site admin without persisting and returns 401 when unauthenticated",
       :aggregate_failures do
      expect do
        post preview_api_pages_path,
             params: { body_markdown: "## Custom Page Preview" }.to_json,
             headers: auth_header
      end.not_to change(Page, :count)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["processed_html"]).to include("Custom Page Preview")

      urls = response.parsed_body.fetch("stylesheet_urls")
      expect(urls).to match(%w[minimal views crayons].map { |name| %r{\Ahttps?://[^/]+/.*/#{name}(?:-[\da-f]+)?\.css} })

      post preview_api_pages_path,
           params: { body_markdown: "## Custom Page Preview" }.to_json,
           headers: v1_headers

      expect(response).to have_http_status(:unauthorized)
    end

    it "returns a Liquid syntax error for malformed Markdown" do
      post preview_api_pages_path, params: { body_markdown: "{% unknown_preview_tag %}" }.to_json, headers: auth_header

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to match("error" => /Liquid syntax error/i, "status" => 422)
    end

    it "returns the Liquid error message for a disabled tag" do
      post preview_api_pages_path, params: { body_markdown: "{% if %}" }.to_json, headers: auth_header

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq("error" => "Liquid#if tag is disabled", "status" => 422)
    end
  end
end
