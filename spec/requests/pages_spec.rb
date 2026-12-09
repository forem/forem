require "rails_helper"

RSpec.describe "Pages" do
  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  after do
    # Make sure we reset this to avoid polluting any subsequent tests
    RequestStore.store[:subforem_id] = nil
  end

  describe "GET /:slug" do
    it "has proper headline for non-top-level" do
      page = create(:page, title: "Edna O'Brien96")
      get "/page/#{page.slug}"
      expect(response.body).to include(CGI.escapeHTML(page.title))
      expect(response.body).to include("/page/#{page.slug}")
    end

    it "has proper headline, classes, and surrogate keys for top-level and InstantClick fetches",
       :aggregate_failures do
      page = create(:page, title: "Edna O'Brien96", is_top_level_path: true)

      get "/#{page.slug}"
      expect(response.body).to include(CGI.escapeHTML(page.title))
      expect(response.body).not_to include("/page/#{page.slug}")
      expect(response.body).to include("stories-show", " pageslug-#{page.slug}")
      expect(response.headers["Surrogate-Key"]).to eq("show-page-#{page.slug}")

      get "/#{page.slug}?i=0123456789"
      expect(response.headers["Surrogate-Key"]).to eq("show-page-#{page.slug}")
    end

    context "with a null byte in the slug URL" do
      it "returns a 400 Bad Request error without raising an unhandled exception for default formats" do
        get "/page/%00.env"
        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include("The request could not be understood (400).")
      end

      it "returns a JSON formatted error for JSON clients" do
        get "/page/%00.json", headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:bad_request)
        expect(response.content_type).to start_with("application/json")
        json_response = response.parsed_body
        expect(json_response["error"]).to eq(I18n.t("application_controller.bad_request"))
      end
    end

    context "when the page has a redirect_to_url set to an external URL" do
      it "redirects permanently to the external URL and tags the cached redirect with the page surrogate key" do
        page = create(:page, redirect_to_url: "https://example.com/target")
        get "/page/#{page.slug}"
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to("https://example.com/target")
        expect(response.headers["Surrogate-Key"]).to include("show-page-#{page.slug}")
      end
    end

    context "when the page has a redirect_to_url set to an internal path" do
      it "redirects permanently to the internal path" do
        page = create(:page, redirect_to_url: "/about")
        get "/page/#{page.slug}"
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to("/about")
      end
    end

    context "when the page has a redirect_to_url and is_top_level_path" do
      it "redirects permanently to the external URL for top-level path with surrogate key" do
        page = create(:page, redirect_to_url: "https://example.com/target", is_top_level_path: true)
        get "/#{page.slug}"
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to("https://example.com/target")
        expect(response.headers["Surrogate-Key"]).to include("show-page-#{page.slug}")
      end
    end

    context "when redirect_if_different_subforem is triggered" do
      it "redirects only when RequestStore subforem_id and page subforem_id are both present and differ",
         :aggregate_failures do
        subforem = create(:subforem)
        other_subforem = create(:subforem, domain: "other.com")
        page = create(:page, slug: "some-page", subforem_id: subforem.id)

        get "/page/#{page.slug}", headers: { "Host" => other_subforem.domain }
        expect(response).to have_http_status(:redirect)

        RequestStore.store[:subforem_id] = 42
        get "/page/#{page.slug}"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(page.title))

        RequestStore.store[:subforem_id] = nil
        get "/page/#{page.slug}"
        expect(response).to have_http_status(:ok)

        page.update_column(:subforem_id, nil)
        get "/page/#{page.slug}"
        expect(response).to have_http_status(:ok)
      end
    end

    context "when json template" do
      let(:json_text) { "{\"foo\": \"bar\"}" }
      let(:page) do
        create(:page, title: "sample_data", template: "json", body_json: json_text, body_html: nil, body_markdown: nil)
      end

      before do
        page.save! # Trigger processing of page.body_html
      end

      it "returns json data" do
        get "/page/#{page.slug}"

        expect(response.media_type).to eq("application/json")
        expect(response.body).to include(json_text)
      end

      it "returns json data for top level template" do
        page.is_top_level_path = true
        page.save!
        get "/#{page.slug}"

        expect(response.media_type).to eq("application/json")
        expect(response.body).to include(json_text)
      end
    end
  end

  describe "GET /:slug.txt" do
    it "renders proper text file when template is txt" do
      page = create(:page, title: "Text page", body_html: "This is a test", template: "txt")
      get "/#{page.slug}.txt"
      expect(response.body).to include(page.processed_html)
      expect(response.media_type).to eq("text/plain")
    end

    it "renders not found when .txt request does not have txt template" do
      page = create(:page, title: "Text page", body_html: "This is a test", template: "contained")
      expect { get "/#{page.slug}.txt" }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "GET /slug/slug/slug/etc." do
    it "renders nested top-level pages with 1 to 5 subdirectories and keys them on their full slug",
       :aggregate_failures do
      segments = %w[first-slug second-slug third-slug fourth-slug fifth-slug sixth-slug]
      page = create(:page, slug: segments.first(2).join("/"), is_top_level_path: true)

      (2..segments.length).each do |depth|
        slug = segments.first(depth).join("/")
        page.update_column(:slug, slug) if depth > 2

        get "/#{slug}"
        expect(response.body).to include(CGI.escapeHTML(page.title))
        expect(response.headers["Surrogate-Key"]).to eq("show-page-#{slug}") if depth == 2
      end
    end

    it "returns not found when five directories, but no page" do
      # 6+ directories will be a non-valid page, so just further testing routing error
      expect { get "/heyhey/hey/hey/hey/hey" }.to raise_error(ActiveRecord::RecordNotFound)
    end

    context "when subforem filtering is disabled" do
      around do |example|
        original = ENV.fetch("NO_SUBFOREM_FILTER", nil)
        ENV["NO_SUBFOREM_FILTER"] = "true"
        example.run
      ensure
        ENV["NO_SUBFOREM_FILTER"] = original
      end

      def page_queries_during(&block)
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "pages"') }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
        queries
      end

      it "looks up a missing slug once before returning not found" do
        queries = page_queries_during do
          expect { get "/heyhey/hey/hey" }.to raise_error(ActiveRecord::RecordNotFound)
        end

        expect(queries.size).to eq(1)
      end

      it "still renders a page from another subforem" do
        page = create(:page, slug: "first-slug/second-slug", is_top_level_path: true,
                             subforem_id: create(:subforem).id)
        get "/#{page.slug}"
        expect(response.body).to include(CGI.escapeHTML(page.title))
      end
    end

    it "returns routing error when 7+ directories" do
      # 6+ directories will be a non-valid page, so just further testing routing error
      expect { get "/heyhey/hey/hey/hey/hey/hey/hey" }.to raise_error(ActionController::RoutingError)
    end
  end

  describe "GET /about" do
    it "has proper headline" do
      get "/about"
      expect(response.body).to include("About")
    end
  end

  describe "GET /community-moderation" do
    it "has proper headline" do
      get "/community-moderation"
      expect(response.body).to include("Community Moderation Guide")
    end
  end

  describe "GET /tag-moderation" do
    it "has proper headline" do
      get "/tag-moderation"
      expect(response.body).to include("Tag Moderation Guide")
    end
  end

  describe "GET /page/post-a-job" do
    it "has proper headline" do
      get "/page/post-a-job"
      expect(response.body).to include("Posting a Job on #{Settings::Community.community_name} Listings")
    end
  end

  describe "GET /api" do
    it "redirects to the API docs" do
      get "/api"
      expect(response.body).to redirect_to("https://developers.forem.com/api")
    end
  end

  describe "GET /privacy" do
    it "has proper headline" do
      get "/privacy"
      expect(response.body).to include("Privacy Policy")
    end
  end

  describe "GET /terms" do
    it "has proper headline" do
      get "/terms"
      expect(response.body).to include("Web Site Terms and Conditions of Use")
    end
  end

  describe "GET /security" do
    it "has proper headline" do
      get "/security"
      expect(response.body).to include("Reporting Vulnerabilities")
    end
  end

  describe "GET /code-of-conduct" do
    it "has proper headline" do
      get "/code-of-conduct"
      expect(response.body).to include("Code of Conduct")
    end
  end

  describe "GET /contact" do
    it "has proper headline" do
      get "/contact"
      expect(response.body).to include("Contact")
      expect(response.body).to include("@#{Settings::General.social_media_handles['twitter']}")
    end
  end

  describe "daily thread redirects (/welcome, /challenge, /checkin)" do
    it "redirects /welcome and /challenge to the latest thread, sanitizes paths, or falls back to notifications",
       :aggregate_failures do
      user = create(:user, id: 1)

      %w[welcome challenge].each do |tag|
        get "/#{tag}"
        expect(response.body).to redirect_to(notifications_path)

        create(:article, :past, user: user, tags: tag, past_published_at: 1.week.ago)
        latest_thread = create(:article, user: user, tags: tag)
        Rails.cache.clear

        get "/#{tag}"
        expect(response.body).to redirect_to(latest_thread.path)

        latest_thread.update_column(:path, "https://attacker.com/hijacked/#{tag}")
        Rails.cache.clear

        get "/#{tag}"
        expect(response.body).to redirect_to("/hijacked/#{tag}")
      end
    end

    it "redirects /checkin to the latest staff thread, sanitizes absolute paths, or falls back to notifications",
       :aggregate_failures do
      get "/checkin"
      expect(response.body).to redirect_to(notifications_path)

      user = create(:user, username: "codenewbiestaff")
      create(:article, :past, user: user, past_published_at: 1.week.ago)
      latest_staff_thread = create(:article, user: user)

      get "/checkin"
      expect(response.body).to redirect_to(latest_staff_thread.path)

      latest_staff_thread.update_column(:path, "https://attacker.com/hijacked/staff")
      get "/checkin"
      expect(response.body).to redirect_to("/hijacked/staff")
    end
  end

  describe "GET /robots.txt" do
    it "has proper text" do
      get "/robots.txt"

      text = "Sitemap: #{URL.url('sitemap-index.xml')}"
      expect(response.body).to include(text)
    end

    context "when requested on a custom domain organization" do
      let(:organization) { create(:organization, custom_domain: "blog.mlh.com") }

      before do
        allow(Settings::General).to receive(:app_domain).and_return("forem.com")
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
        FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(organization))
      end

      it "serves sitemap and agent guidance on the requested custom domain", :aggregate_failures do
        get "http://blog.mlh.com/robots.txt"
        expect(response.body).to include("Sitemap: http://blog.mlh.com/sitemap-index.xml")

        get "http://blog.mlh.com/llms.txt"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("http://blog.mlh.com/api/v1/openapi.json")
        expect(response.body).to include("http://forem.com/code-of-conduct")
      end
    end
  end

  describe "GET /.well-known/ai.txt" do
    it "does not publish an experimental policy document" do
      expect { get "/.well-known/ai.txt" }.to raise_error(ActionController::RoutingError)
    end
  end

  describe "GET /api/v1/openapi.json" do
    it "serves the generated OpenAPI description" do
      get "/api/v1/openapi.json"

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/json")
      expect(response.parsed_body["paths"]).to be_present
    end

    it "redirects the paths automated clients probe for a spec" do
      %w[/openapi.json /api-docs /api_docs /api/docs /api/v1/docs
         /api/v1/docs/api_v1.json /api_docs/v1.json /swagger/v1/api_v1.json
         /.well-known/openapi.json].each do |probe_path|
        get probe_path
        expect(response).to redirect_to("/api/v1/openapi.json")
      end
    end
  end

  describe "GET /llms.txt" do
    it "renders the agent guidance" do
      get "/llms.txt"

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/plain")
      expect(response.body).to include("# #{Settings::Community.community_name}")
      expect(response.body).to include("## API")
      expect(response.body).to include(URL.url("api/v1/openapi.json"))
      expect(response.body).not_to include(".well-known/ai.txt")
    end

    context "when AI disclosure is enabled" do
      before { allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true) }

      it "documents nuanced disclosure requirements before its file lists" do
        get "/llms.txt"

        disclosure_position = response.body.index("ai_disclosure_level")
        api_position = response.body.index("## API")

        expect(disclosure_position).to be < api_position
        expect(response.body).not_to include("## AI disclosure")
        expect(response.body).to include("AI-assisted and fully autonomous articles are allowed")
        expect(response.body).to include("some_ai")
        expect(response.body).to include("fully_autonomous")
        expect(response.body).to include("human remains accountable")
        expect(response.body).not_to include("comment[ai_disclosure_level]")
      end
    end

    context "when AI disclosure is disabled" do
      before { allow(Settings::General).to receive(:enable_ai_disclosure).and_return(false) }

      it "omits the disclosure instructions" do
        get "/llms.txt"

        expect(response.body).not_to include("ai_disclosure_level")
      end
    end
  end

  describe "GET /report-abuse" do
    context "when provided the referer" do
      it "prefills with the provided url" do
        url = Faker::Internet.url
        get "/report-abuse", headers: { referer: url }
        expect(response.body).to include(url)
      end

      it "prefills a valid multibyte UTF-8 referer sent as ASCII-8BIT and strips ?i=i" do
        referer = "https://dev.to/user/caf\xC3\xA9?i=i".b
        get "/report-abuse", headers: { "HTTP_REFERER" => referer }

        expect(response).to have_http_status(:ok)
        expect(response.body.encoding).to eq(Encoding::UTF_8)
        expect(response.body).to be_valid_encoding
        expect(response.body).to include("https://dev.to/user/café")
        expect(response.body).not_to include("?i=i")
      end

      it "ignores an ASCII-8BIT referer containing invalid UTF-8 bytes without raising Encoding::CompatibilityError" do
        malformed_referer = "1 \xC0\xA7\xC0\xA2%2527%2522".b
        get "/report-abuse", headers: { "HTTP_REFERER" => malformed_referer }

        expect(response).to have_http_status(:ok)
        expect(response.body.encoding).to eq(Encoding::UTF_8)
        expect(response.body).to be_valid_encoding
        expect(response.body).not_to include("%2527%2522")
      end
    end

    context "when provided query parameters" do
      it "falls back from blank reported_url to url param" do
        url = "https://dev.to/some-post?i=i"
        get "/report-abuse", params: { reported_url: "", url: url }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("https://dev.to/some-post")
        expect(response.body).not_to include("?i=i")
      end

      it "falls back from whitespace-only reported_url and url params to referer" do
        valid_referer = "https://dev.to/fallback-post?i=i"
        get "/report-abuse", params: { reported_url: "   ", url: "" }, headers: { "HTTP_REFERER" => valid_referer.b }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("https://dev.to/fallback-post")
        expect(response.body).not_to include("?i=i")
      end

      it "ignores non-string url or billboard params without raising an error" do
        get "/report-abuse", params: { reported_url: ["invalid"], url: { nested: "value" }, billboard: ["123"] }

        expect(response).to have_http_status(:ok)
      end

      it "ignores a malformed billboard param that cannot generate an admin billboard path" do
        get "/report-abuse", params: { billboard: "." }

        expect(response).to have_http_status(:ok)
      end

      it "prefills the admin billboard path when a valid billboard id is provided" do
        get "/report-abuse", params: { billboard: "42" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(admin_billboard_path("42"))
      end
    end
  end

  describe "Embedded page mode (?mode=embed)" do
    it "renders a contained page without navigation chrome while preserving content and surrogate keys" do
      page = create(:page, slug: "embedded-contained", title: "Embedded Contained Page",
                           body_markdown: "Embedded body text")

      get "/page/#{page.slug}", params: { mode: "embed" }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Surrogate-Key"]).to eq("show-page-#{page.slug}")
      expect(response.body).to include("hidden-shell")
      expect(response.body).to include("Embedded Contained Page")
      expect(response.body).to include("Embedded body text")
      expect(response.body).not_to include('class="crayons-header')
      expect(response.body).not_to include('class="crayons-footer')
      expect(response.body).not_to include("page_fixed_bottom")
    end

    it "omits the left sidebar on nav_bar_included pages when embedded" do
      page = create(
        :page,
        slug: "embedded-with-nav",
        title: "Embedded Nav Page",
        template: "nav_bar_included",
        body_markdown: "Main embedded content",
      )

      get "/page/#{page.slug}", params: { mode: "embed" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Main embedded content")
      expect(response.body).not_to include("crayons-layout--2-cols")
      expect(response.body).not_to include('class="crayons-header')
    end

    it "renders top-level and static pages without chrome when ?mode=embed is passed", :aggregate_failures do
      top_page = create(:page, slug: "top-embedded", title: "Top Embedded", is_top_level_path: true,
                               body_markdown: "Top content")

      get "/#{top_page.slug}", params: { mode: "embed" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Top content")
      expect(response.body).to include("hidden-shell")
      expect(response.body).not_to include('class="crayons-header')

      get "/about", params: { mode: "embed" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("hidden-shell")
      expect(response.body).not_to include('class="crayons-header')
    end

    it "renders organization custom pages without the org header or custom-domain redirect when embedded" do
      organization = create(:organization, slug: "embed-org", custom_domain: "custom.embed-org.example")
      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
      FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor[organization])
      create(:article, organization: organization, score: 5)
      create(
        :page,
        organization: organization,
        slug: "embed-org/showcase",
        title: "Org Showcase",
        template: "full_within_layout",
        body_markdown: "Organization embedded body",
      )

      get "/#{organization.slug}/p/showcase", params: { mode: "embed" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Organization embedded body")
      expect(response.body).to include("hidden-shell")
      expect(response.body).not_to include('class="crayons-header')
      expect(response.body).not_to include("profile-header")
    ensure
      FeatureFlag.disable(:org_readme, FeatureFlag::Actor[organization]) if organization
      FeatureFlag.disable(:org_custom_domain, FeatureFlag::Actor[organization]) if organization
    end

    it "preserves ?mode=embed when redirecting to a page's subforem domain" do
      target_subforem = create(:subforem, domain: "target.example.com")
      other_subforem = create(:subforem, domain: "other.example.com")
      page = create(:page, slug: "subforem-embed", subforem_id: target_subforem.id)

      get "/page/#{page.slug}", params: { mode: "embed" }, headers: { "Host" => other_subforem.domain }

      expect(response).to have_http_status(:moved_permanently)
      expect(response.headers["Location"]).to end_with("/page/#{page.slug}?mode=embed")
    end
  end

  describe "feature-flagged page cache headers" do
    let(:allowed_user) { create(:user) }
    let(:denied_user) { create(:user) }

    it "keeps edge caching for unflagged pages across nested and top-level routes", :aggregate_failures do
      nested_page = create(:page, slug: "public-nested", is_top_level_path: false, body_markdown: "Public nested")
      top_page = create(:page, slug: "public-top", is_top_level_path: true, body_markdown: "Public top")
      two_segment_page = create(:page, slug: "public-dir/leaf", is_top_level_path: true, body_markdown: "Public leaf")

      ["/page/#{nested_page.slug}", "/#{top_page.slug}", "/#{two_segment_page.slug}"].each do |path|
        get path
        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to eq("public, no-cache")
        expect(response.headers["Surrogate-Control"]).to be_present
        expect(response.headers["X-Accel-Expires"]).to be_present
      end
    end

    it "prevents edge caching on both allowed and denied responses for feature-flagged pages", :aggregate_failures do
      nested_page = create(:page, slug: "gated-nested", is_top_level_path: false, body_markdown: "Secret nested")
      top_page = create(:page, slug: "gated-top", is_top_level_path: true, body_markdown: "Secret top")
      two_segment_page = create(:page, slug: "gated-dir/leaf", is_top_level_path: true, body_markdown: "Secret leaf")
      pages = [
        [nested_page, "/page/#{nested_page.slug}", "Secret nested"],
        [top_page, "/#{top_page.slug}", "Secret top"],
        [two_segment_page, "/#{two_segment_page.slug}", "Secret leaf"],
      ]

      # Anonymous viewer is denied with private, no-store (never cached by Fastly)
      pages.each do |page, path, secret_text|
        FeatureFlag.enable(page.feature_flag_name, allowed_user)

        get path
        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include(secret_text)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["X-Accel-Expires"]).to be_nil
      end

      # Signed-in user without access is denied with private, no-store
      sign_in denied_user
      pages.each do |_, path, secret_text|
        get path
        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include(secret_text)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["X-Accel-Expires"]).to be_nil
      end

      # Signed-in user with access gets the page with private, no-store
      sign_out denied_user
      sign_in allowed_user
      pages.each do |_, path, secret_text|
        get path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(secret_text)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["X-Accel-Expires"]).to be_nil
      end
    ensure
      pages&.each { |page, _, _| FeatureFlag.remove(page.feature_flag_name) }
    end
  end
end
