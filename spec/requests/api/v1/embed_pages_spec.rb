require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::EmbedPages" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) do
    create(:user, :without_profile, username: "alicebuilder", name: "Alice Builder", profile_image: nil)
  end
  let_it_be(:other_user, refind: true) do
    create(:user, :without_profile, username: "bobviewer", name: "Bob Viewer", profile_image: nil)
  end
  let_it_be(:user_api_secret, refind: true) { create(:api_secret, user: user) }

  let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:headers) { v1_headers.merge("api-key" => user_api_secret.secret) }
  let(:embed_html) do
    <<~HTML
      <div id="shader-demo">Interactive Shader</div>
      <script>document.getElementById("shader-demo").dataset.ready = "1";</script>
    HTML
  end
  let(:create_params) do
    {
      title: "Shader Demo",
      slug_suffix: "Shader Demo!",
      description: "Interactive WebGL widget",
      body_html: embed_html
    }
  end

  before do
    FeatureFlag.add(:user_embed_pages)
  end

  after do
    FeatureFlag.disable(:user_embed_pages)
    FeatureFlag.disable(:user_embed_pages, user)
    FeatureFlag.disable(:user_embed_pages, FeatureFlag::Actor[user])
    FeatureFlag.disable(:user_embed_pages, other_user)
    FeatureFlag.disable(:user_embed_pages, FeatureFlag::Actor[other_user])
  end

  def create_user_embed(owner, suffix, body_html: "<p>#{suffix}</p>", title: "Widget #{suffix}")
    create(
      :page,
      user: owner,
      title: title,
      description: "desc",
      slug: "#{owner.username}/embed/#{suffix}",
      template: Page::EMBED_HTML_TEMPLATE,
      body_markdown: nil,
      body_html: body_html,
    )
  end

  describe "authentication, feature flag gating, and moderation controls" do
    let_it_be(:existing_embed, refind: true) do
      create(
        :page,
        user: user,
        title: "Widget existing",
        description: "desc",
        slug: "#{user.username}/embed/existing",
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<p>existing</p>",
      )
    end

    it "rejects unauthenticated and invalid API key callers with 401 and no-store headers", :aggregate_failures do
      [v1_headers, v1_headers.merge("api-key" => "invalid-secret")].each do |headers|
        get api_embed_pages_path, headers: headers
        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["Cache-Control"]).to include("no-store")

        get api_embed_page_path(existing_embed.id), headers: headers
        expect(response).to have_http_status(:unauthorized)

        post api_embed_pages_path, params: create_params.to_json, headers: headers
        expect(response).to have_http_status(:unauthorized)

        put api_embed_page_path(existing_embed.id), params: { title: "Nope" }.to_json, headers: headers
        expect(response).to have_http_status(:unauthorized)

        delete api_embed_page_path(existing_embed.id), headers: headers
        expect(response).to have_http_status(:unauthorized)

        post preview_api_embed_pages_path, params: { body_html: "<p>Hi</p>" }.to_json, headers: headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    it "returns 404 across all actions when user_embed_pages feature flag is disabled", :aggregate_failures do
      get api_embed_pages_path, headers: headers
      expect(response).to have_http_status(:not_found)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")

      get api_embed_page_path(existing_embed.id), headers: headers
      expect(response).to have_http_status(:not_found)

      post api_embed_pages_path, params: create_params.to_json, headers: headers
      expect(response).to have_http_status(:not_found)

      patch api_embed_page_path(existing_embed.id), params: { title: "Updated" }.to_json, headers: headers
      expect(response).to have_http_status(:not_found)

      delete api_embed_page_path(existing_embed.id), headers: headers
      expect(response).to have_http_status(:not_found)

      post preview_api_embed_pages_path, params: { body_html: "<p>Hi</p>" }.to_json, headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "blocks suspended, spam, limited, and unregistered users with 401", :aggregate_failures do
      FeatureFlag.enable(:user_embed_pages, FeatureFlag::Actor[user])

      %i[suspended spam limited].each do |role|
        user.add_role(role)

        get api_embed_pages_path, headers: headers
        expect(response).to have_http_status(:unauthorized)

        post api_embed_pages_path, params: create_params.to_json, headers: headers
        expect(response).to have_http_status(:unauthorized)

        post preview_api_embed_pages_path, params: { body_html: "<p>Hi</p>" }.to_json, headers: headers
        expect(response).to have_http_status(:unauthorized)

        user.remove_role(role)
      end

      user.update!(registered: false)
      get api_embed_pages_path, headers: headers
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "CRUD and preview lifecycle" do
    before do
      FeatureFlag.enable(:user_embed_pages, FeatureFlag::Actor[user])
    end

    it "lists, shows by numeric id, creates, serves sandboxed, updates, and deletes embed pages",
       :aggregate_failures do
      first_page = create_user_embed(user, "alpha", title: "Alpha Widget")
      numeric_slug_page = create_user_embed(user, "20261221220107123456", title: "Timestamp Widget")
      create_user_embed(other_user, "other-secret")

      # List
      get api_embed_pages_path, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
      expect(response.parsed_body.pluck("id")).to eq([first_page.id, numeric_slug_page.id])
      expect(response.parsed_body.first).to include(
        "id" => first_page.id,
        "title" => "Alpha Widget",
        "slug" => "#{user.username}/embed/alpha",
        "slug_suffix" => "alpha",
        "template" => Page::EMBED_HTML_TEMPLATE,
        "body_html" => "<p>alpha</p>",
        "user_id" => user.id,
        "embed_url" => URL.url("/#{user.username}/embed/alpha"),
        "liquid_tag" => "{% embed #{URL.url("/#{user.username}/embed/alpha")} %}",
      )

      # Show strictly by numeric ID (rejecting slug suffixes, coerced strings, and leading zeros)
      get api_embed_page_path(first_page.id), headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["slug"]).to eq(first_page.slug)

      get api_embed_page_path(numeric_slug_page.id), headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["slug_suffix"]).to eq("20261221220107123456")

      ["alpha", "20261221220107123456", "#{first_page.id}abc", "0#{first_page.id}", "0"].each do |invalid_id|
        get api_embed_page_path(invalid_id), headers: headers
        expect(response).to have_http_status(:not_found)
      end

      # Create with extra forbidden attributes ignored
      expect do
        post api_embed_pages_path, params: create_params.merge(
          user_id: other_user.id,
          organization_id: create(:organization).id,
          is_top_level_path: true,
          position: 9,
          body_markdown: "# Ignored",
        ).to_json, headers: headers
      end.to change { user.pages.embed_html.count }.by(1)

      expect(response).to have_http_status(:created)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      created = Page.find(response.parsed_body["id"])
      expect(created).to have_attributes(
        user_id: user.id,
        organization_id: nil,
        event_id: nil,
        slug: "#{user.username}/embed/shader-demo",
        template: Page::EMBED_HTML_TEMPLATE,
        body_html: embed_html,
        processed_html: embed_html,
        body_markdown: nil,
        is_top_level_path: false,
        position: 0,
      )
      expect(response.parsed_body).to include(
        "slug_suffix" => "shader-demo",
        "embed_url" => URL.url("/#{user.username}/embed/shader-demo"),
        "liquid_tag" => "{% embed #{URL.url("/#{user.username}/embed/shader-demo")} %}",
      )

      # Served strictly inside sandboxed embed endpoint and never via /page/:slug
      get "/#{created.slug}", params: { mode: "embed" }, headers: { "Sec-Fetch-Dest" => "iframe" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-forem-wrapper-script="1"')
      expect(response.headers["Content-Security-Policy"])
        .to include("script-src 'unsafe-inline';", "connect-src 'none'")
      expect { get "/page/#{created.slug}" }.to raise_error(ActiveRecord::RecordNotFound)

      # Partial PATCH update preserves slug when omitted
      patch api_embed_page_path(created.id), params: { body_html: "<p>v2</p>" }.to_json, headers: headers
      expect(response).to have_http_status(:ok)
      expect(created.reload).to have_attributes(slug: "#{user.username}/embed/shader-demo", body_html: "<p>v2</p>")

      # PUT rename updates slug, defaults blank description, and busts both old and new caches
      allow(Pages::BustCacheWorker).to receive(:perform_async)
      put api_embed_page_path(created.id),
          params: { title: "Shader v3", slug_suffix: "shader-v3", description: "", body_html: "<p>v3</p>" }.to_json,
          headers: headers
      expect(response).to have_http_status(:ok)
      expect(created.reload).to have_attributes(
        title: "Shader v3",
        slug: "#{user.username}/embed/shader-v3",
        description: user.name,
        body_html: "<p>v3</p>",
      )
      expect(Pages::BustCacheWorker).to have_received(:perform_async)
        .with("#{user.username}/embed/shader-v3", nil, user.id)
      expect(Pages::BustCacheWorker).to have_received(:perform_async)
        .with("#{user.username}/embed/shader-demo", nil, user.id)

      # Delete
      expect do
        delete api_embed_page_path(created.id), headers: headers
      end.to change(Page, :count).by(-1)
      expect(response).to have_http_status(:no_content)
      expect(Page.exists?(created.id)).to be(false)
    end

    it "supports wrapped embed_page/page payloads, full user slugs, and verbatim Liquid content",
       :aggregate_failures do
      liquid_html = "<p>{% github forem/forem %} {{ site.name }}</p>"

      post api_embed_pages_path,
           params: {
             embed_page: {
               title: "Wrapped Create",
               slug: "#{user.username}/embed/wrapped-slug",
               body_html: liquid_html
             }
           }.to_json,
           headers: headers
      expect(response).to have_http_status(:created)
      created = Page.find(response.parsed_body["id"])
      expect(created.slug).to eq("#{user.username}/embed/wrapped-slug")
      expect(created.processed_html).to eq(liquid_html)
      expect(created.description).to eq(user.name)

      patch api_embed_page_path(created.id),
            params: { page: { title: "Page Wrapper Update", slug: "/#{user.username}/embed/renamed-slug" } }.to_json,
            headers: headers
      expect(response).to have_http_status(:ok)
      expect(created.reload).to have_attributes(
        title: "Page Wrapper Update",
        slug: "#{user.username}/embed/renamed-slug",
      )

      # Explicit null or blank slug_suffix falls back to slug on create and update
      post api_embed_pages_path,
           params: {
             title: "Null Suffix Fallback",
             slug_suffix: nil,
             slug: "#{user.username}/embed/null-suffix-fallback",
             body_html: "<p>Null fallback</p>"
           }.to_json,
           headers: headers
      expect(response).to have_http_status(:created)
      null_fallback = Page.find(response.parsed_body["id"])
      expect(null_fallback.slug).to eq("#{user.username}/embed/null-suffix-fallback")

      post api_embed_pages_path,
           params: {
             title: "Blank Suffix Fallback",
             slug_suffix: "",
             slug: "#{user.username}/embed/blank-suffix-fallback",
             body_html: "<p>Blank fallback</p>"
           }.to_json,
           headers: headers
      expect(response).to have_http_status(:created)
      expect(response.parsed_body["slug"]).to eq("#{user.username}/embed/blank-suffix-fallback")

      put api_embed_page_path(null_fallback.id),
          params: { slug_suffix: nil, slug: "#{user.username}/embed/renamed-fallback" }.to_json,
          headers: headers
      expect(response).to have_http_status(:ok)
      expect(null_fallback.reload.slug).to eq("#{user.username}/embed/renamed-fallback")

      # Stray query params (?page=, ?title=, ?body_html=) never override JSON body wrappers or flat fields
      post "#{api_embed_pages_path}?page=1&title=QueryOverride",
           params: {
             embed_page: {
               title: "Query Safe Wrapped",
               slug_suffix: "query-safe-wrapped",
               body_html: "<p>Wrapped</p>"
             }
           }.to_json,
           headers: headers
      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to include("title" => "Query Safe Wrapped", "slug_suffix" => "query-safe-wrapped")

      post "#{api_embed_pages_path}?page=1&title=QueryOverride",
           params: {
             page: {
               title: "Query Safe Page Wrapper",
               slug_suffix: "query-safe-page-wrapper",
               body_html: "<p>Page Wrapped</p>"
             }
           }.to_json,
           headers: headers
      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to include(
        "title" => "Query Safe Page Wrapper",
        "slug_suffix" => "query-safe-page-wrapper",
      )

      post "#{api_embed_pages_path}?page=1&title=QueryOverride&body_html=Injected",
           params: {
             title: "Query Safe Unwrapped",
             slug_suffix: "query-safe-unwrapped",
             body_html: "<p>Unwrapped</p>"
           }.to_json,
           headers: headers
      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to include(
        "title" => "Query Safe Unwrapped",
        "slug_suffix" => "query-safe-unwrapped",
        "body_html" => "<p>Unwrapped</p>",
      )

      post "#{preview_api_embed_pages_path}?body_html=QueryInjected",
           params: { body_html: "<p>Body Preview Only</p>" }.to_json,
           headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["wrapped_html"]).to include("<p>Body Preview Only</p>")
      expect(response.parsed_body["wrapped_html"]).not_to include("QueryInjected")
    end

    it "keeps member lookup ID-only so retrying DELETE never collides with a numeric slug_suffix",
       :aggregate_failures do
      target_page = create_user_embed(user, "primary-target", title: "Primary Target")
      colliding_slug_page = create_user_embed(user, target_page.id.to_s, title: "Numeric Slug Page")

      delete api_embed_page_path(target_page.id), headers: headers
      expect(response).to have_http_status(:no_content)
      expect(Page.exists?(target_page.id)).to be(false)
      expect(Page.exists?(colliding_slug_page.id)).to be(true)

      # Retrying the same DELETE or PUT against target_page.id returns 404 and leaves colliding_slug_page untouched
      delete api_embed_page_path(target_page.id), headers: headers
      expect(response).to have_http_status(:not_found)
      expect(Page.exists?(colliding_slug_page.id)).to be(true)

      put api_embed_page_path(target_page.id), params: { body_html: "<p>mutated</p>" }.to_json, headers: headers
      expect(response).to have_http_status(:not_found)
      expect(colliding_slug_page.reload.body_html).to eq("<p>#{target_page.id}</p>")
    end

    it "reloads under a row lock on update so serialized slug reflects an intervening rename", :aggregate_failures do
      page = create_user_embed(user, "before-rename", title: "Original")
      renamed_slug = "#{user.username}/embed/after-rename"
      limiter = instance_double(RateLimitChecker)
      allow(user).to receive(:rate_limiter).and_return(limiter)
      allow(limiter).to receive(:consume!).with(:embed_page_update) do
        Page.find(page.id).update!(slug: renamed_slug)
      end

      allow(user_api_secret).to receive(:user).and_return(user)
      allow(ApiSecret).to receive(:includes).with(:user).and_return(ApiSecret)
      allow(ApiSecret).to receive(:find_by).with(secret: user_api_secret.secret).and_return(user_api_secret)

      patch api_embed_page_path(page.id),
            params: { body_html: "<p>concurrent-update</p>" }.to_json,
            headers: headers

      expect(response).to have_http_status(:ok)
      expect(page.reload).to have_attributes(slug: renamed_slug, body_html: "<p>concurrent-update</p>")
      expect(response.parsed_body).to include(
        "slug" => renamed_slug,
        "slug_suffix" => "after-rename",
        "embed_url" => URL.url("/#{renamed_slug}"),
        "liquid_tag" => "{% embed #{URL.url("/#{renamed_slug}")} %}",
      )
    end

    it "renders sandboxed HTML from POST /api/embed_pages/preview and rejects oversized bodies", :aggregate_failures do
      post preview_api_embed_pages_path,
           params: { body_html: '<iframe srcdoc="x"></iframe><div id="api-preview">Hello</div>' }.to_json,
           headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      wrapped = response.parsed_body.fetch("wrapped_html")
      expect(wrapped).to include('<div id="api-preview">Hello</div>')
      expect(wrapped).to include('data-forem-wrapper-script="1"')
      expect(wrapped).to include("connect-src 'none'")
      expect(wrapped).not_to include('srcdoc="x"')

      post preview_api_embed_pages_path,
           params: { body_html: "a" * (Page::MAX_EMBED_HTML_BYTES + 1) }.to_json,
           headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to be_present

      [{}, { body_html: nil }].each do |missing_body|
        post preview_api_embed_pages_path, params: missing_body.to_json, headers: headers
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to eq("body_html is required")
      end
    end

    it "prevents accessing or mutating another user's embeds or org/site pages", :aggregate_failures do
      FeatureFlag.enable(:user_embed_pages, FeatureFlag::Actor[other_user])
      other_embed = create_user_embed(other_user, "private-widget")
      org = create(:organization)
      org_embed = create(
        :page,
        organization: org,
        slug: "#{org.slug}/embed/org-widget",
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<p>Org</p>",
      )
      site_page = create(:page, slug: "public-site-page")
      user.add_role(:super_admin)

      [other_embed.id, "private-widget", org_embed.id, site_page.id, 99_999_999_999_999_999_999].each do |target_id|
        get api_embed_page_path(target_id), headers: headers
        expect(response).to have_http_status(:not_found)

        put api_embed_page_path(target_id), params: { body_html: "<p>hijack</p>" }.to_json, headers: headers
        expect(response).to have_http_status(:not_found)

        delete api_embed_page_path(target_id), headers: headers
        expect(response).to have_http_status(:not_found)
      end

      expect(other_embed.reload.body_html).to eq("<p>private-widget</p>")
      expect(Page.exists?(org_embed.id)).to be(true)
      expect(Page.exists?(site_page.id)).to be(true)
    end

    it "rejects invalid slugs, template switches, malformed types, oversized/complex HTML, and over-cap creation",
       :aggregate_failures do
      existing = create_user_embed(user, "taken")

      ["", "!!!", "#{other_user.username}/embed/demo", "#{user.username}/demo",
       "embed/demo", "#{user.username}/embed/a/b", "taken"].each do |bad_slug|
        post api_embed_pages_path,
             params: create_params.except(:slug_suffix).merge(slug: bad_slug).to_json,
             headers: headers
        expect(response).to have_http_status(:unprocessable_entity)
      end

      post api_embed_pages_path, params: { embed_page: "not-an-object" }.to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      post api_embed_pages_path, params: { page: "not-an-object" }.to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      post api_embed_pages_path,
           params: create_params.merge(slug_suffix: nil, slug: nil).to_json,
           headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      post api_embed_pages_path, params: create_params.merge(body_html: ["array"]).to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      post api_embed_pages_path, params: create_params.merge(slug_suffix: ["array"]).to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      post api_embed_pages_path, params: create_params.merge(template: "full_within_layout").to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      put api_embed_page_path(existing.id), params: { template: "full_within_layout" }.to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.headers["X-Error-Text"]).to include(I18n.t("models.page.embed_html_template_immutable"))
      expect(existing.reload.template).to eq(Page::EMBED_HTML_TEMPLATE)

      post api_embed_pages_path, params: create_params.merge(body_html: "").to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      post api_embed_pages_path,
           params: create_params.merge(body_html: "a" * (Page::MAX_EMBED_HTML_BYTES + 1)).to_json,
           headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      post api_embed_pages_path,
           params: create_params.merge(body_html: "#{'<div>' * 300}deep#{'</div>' * 300}").to_json,
           headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to include(I18n.t("models.page.embed_html_too_complex"))

      stub_const("Page::MAX_USER_EMBED_PAGES", 1)
      post api_embed_pages_path, params: create_params.to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to include(I18n.t("models.page.user_embed_pages_limit_reached", max: 1))
    end

    it "enforces creation, update, and preview rate limits with 429 and Retry-After", :aggregate_failures do
      existing = create_user_embed(user, "ratelimited")
      limiter = instance_double(RateLimitChecker)
      allow(user).to receive(:rate_limiter).and_return(limiter)
      allow(limiter).to receive(:consume!).with(:embed_page_creation)
        .and_raise(RateLimitChecker::LimitReached.new(60))
      allow(limiter).to receive(:consume!).with(:embed_page_update)
        .and_raise(RateLimitChecker::LimitReached.new(30))
      allow(limiter).to receive(:consume!).with(:embed_page_preview)
        .and_raise(RateLimitChecker::LimitReached.new(60))

      # Inject stubbed user via current_user/api_secret lookup
      allow(user_api_secret).to receive(:user).and_return(user)
      allow(ApiSecret).to receive(:includes).with(:user).and_return(ApiSecret)
      allow(ApiSecret).to receive(:find_by).with(secret: user_api_secret.secret).and_return(user_api_secret)

      post api_embed_pages_path, params: create_params.to_json, headers: headers
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"]).to eq(60)

      put api_embed_page_path(existing.id), params: { body_html: "<p>new</p>" }.to_json, headers: headers
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"]).to eq(30)

      post preview_api_embed_pages_path, params: { body_html: "<p>preview</p>" }.to_json, headers: headers
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"]).to eq(60)
    end
  end
end
