require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Organization Custom Domain Routing" do
  before_all { RequestStore.clear! }

  let_it_be(:organization, refind: true) { create(:organization, custom_domain: "custom.org") }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  before do
    allow(Settings::General).to receive(:app_domain).and_return("forem.com")
  end

  context "when the custom domain feature is disabled" do
    before do
      FeatureFlag.disable(:org_custom_domain, FeatureFlag::Actor.new(organization))
    end

    it "falls back to default root behavior and serves main-domain org profile and articles without redirecting",
       :aggregate_failures do
      get "http://custom.org/"
      expect(response).to have_http_status(:success)
      expect(response.body).not_to include(organization.name)

      article = create(:article, organization: organization, user: user, title: "Test Article Content")

      get "http://forem.com/#{organization.slug}"
      expect(response).to have_http_status(:success)
      expect(response.body).to include("<link rel=\"canonical\" href=\"http://forem.com/#{organization.slug}\" />")
      expect(response.body).to include("<meta property=\"og:url\" content=\"http://forem.com/#{organization.slug}\" />")

      get "http://forem.com/#{organization.slug}/#{article.slug}"
      expect(response).to have_http_status(:success)
    end
  end

  context "when the custom domain feature is enabled" do
    let_it_be(:article, refind: true) do
      create(:article, organization: organization, user: user, title: "Test Article Content",
                       with_tags: false, with_main_image: false)
    end

    before do
      FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(organization))
    end

    after do
      FeatureFlag.disable(:org_custom_domain, FeatureFlag::Actor.new(organization))
    end

    it "routes root path to the org profile with canonical links, main-domain header links, and brand topbar styling",
       :aggregate_failures do
      organization.update!(bg_color_hex: "#1ab394", text_color_hex: "#ffffff")

      get "http://custom.org/"

      expect(response).to have_http_status(:success)
      expect(response.body).to include(organization.name)
      expect(response.body).to include('<link rel="canonical" href="http://custom.org" />')
      expect(response.body).to include('<meta property="og:url" content="http://custom.org" />')
      expect(response.body).to match(%r{href="http://forem\.com/?" class="site-logo"})
      expect(response.body).to match(%r{action="http://forem\.com/search"})
      expect(response.body).to match(%r{href="http://forem\.com/enter})
      expect(response.body).to include("#topbar { background: #1ab394 !important; }")
    end

    describe "non-HTML Accept headers on the root path" do
      it "returns an uncacheable 404 for non-HTML Accept headers and still renders HTML for browsers",
         :aggregate_failures do
        get "http://custom.org/", headers: { "Accept" => "application/json" }
        expect(response).to have_http_status(:not_found)
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Vary"]).to include("Accept")

        get "http://custom.org/", headers: { "Accept" => "application/rss+xml" }
        expect(response).to have_http_status(:not_found)

        get "http://custom.org/", headers: { "Accept" => "text/html" }
        expect(response).to have_http_status(:success)
        expect(response.body).to include(organization.name)
        expect(response.headers["Surrogate-Control"]).to be_present
      end
    end

    describe "API routing" do
      it "does not intercept /api endpoints on a custom domain" do
        get "http://custom.org/api/articles"
        # Assuming the API route exists and returns 200 or 4xx, but not a 404 from the custom domain catch-all
        # Assert the request was routed through the API controller/action
        # rather than being intercepted by the custom-domain root handling.
        expect(request.path_parameters[:controller]).to eq("api/v0/articles")
        expect(request.path_parameters[:action]).to eq("index")
      end
    end

    describe "article routing" do
      it "omits only the configured hidden billboard locations on custom domains", :aggregate_failures do
        url = "http://custom.org/#{article.slug}"
        fixed_bottom = '[data-async-url$="/post_fixed_bottom"]'
        sidebar = '[data-async-url$="/post_sidebar"]'

        get url
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css(fixed_bottom)).to be_present
        expect(doc.at_css(sidebar)).to be_present

        article.update!(hidden_billboard_locations: %w[post_fixed_bottom post_sidebar])

        [url, "#{url}?i=i"].each do |article_url|
          get article_url
          expect(response).to have_http_status(:ok)
          expect(response.headers["Surrogate-Control"]).to be_present
          expect(response.headers["Surrogate-Key"].split).to include(article.record_key)
          doc = Nokogiri::HTML(response.body)
          expect(doc.at_css(fixed_bottom)).to be_nil
          expect(doc.at_css(sidebar)).to be_nil
          expect(doc.at_css('[data-async-url$="/post_comments"]')).to be_present
          expect(doc.at_css('[data-async-url$="/post_sidebar_secondary"]')).to be_present
        end
      end

      it "renders article content and routes /:slug, fetch/preload, reserved-prefix slugs, and /:org_slug/:slug",
         :aggregate_failures do
        article
        article_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          article_queries << sql if sql.include?(%("articles"."slug" =))
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "http://custom.org/#{article.slug}"
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(
          "Test Article Content",
          article.processed_html_final,
          CGI.escapeHTML(user.name),
          CGI.escapeHTML(organization.name),
        )
        expect(response.headers["Surrogate-Key"]).to include(article.record_key)
        expect(article_queries).not_to be_empty
        expect(article_queries).to all(
          include(%("articles"."processed_html"))
            .and(exclude(%("articles".*)))
            .and(include(%("articles"."cached_user")))
            .and(include(%("articles"."cached_organization")))
            .and(exclude("semantic_embedding"))
            .and(exclude("reading_list_document")),
        )

        get "http://custom.org/#{article.slug}", headers: { "Sec-Fetch-Dest" => "empty", "Sec-Fetch-Mode" => "cors" }
        expect(response).to have_http_status(:success)
        expect(response.body).to include("Test Article Content")

        api2_article = create(:article, slug: "api2-announcement", organization: organization, user: user,
                                        title: "API 2.0 Post")
        get "http://custom.org/#{api2_article.slug}"
        expect(response).to have_http_status(:success)
        expect(response.body).to include("API 2.0 Post")

        get "http://custom.org/#{organization.slug}/#{article.slug}"
        expect(response).to have_http_status(:success)
        expect(response.body).to include("Test Article Content")
      end

      it "redirects to the main app domain for articles not belonging to the organization" do
        other_article = create(:article, user: user)
        get "http://custom.org/#{other_article.slug}"

        expect(response).to redirect_to("http://forem.com/#{other_article.slug}")
        expect(response).to have_http_status(:moved_permanently)
      end
    end

    describe "feed routing" do
      it "routes /feed and /rss to the organization's feed, returning only organization articles",
         :aggregate_failures do
        create(:article, user: user, title: "Other Article Title")

        %w[/feed /rss].each do |feed_path|
          get "http://custom.org#{feed_path}"

          expect(response).to have_http_status(:success)
          expect(response.content_type).to include("application/xml")
          expect(response.body).to include("Test Article Content")
          expect(response.body).not_to include("Other Article Title")
          expect(response.body).to include("<link>http://custom.org</link>")
          expect(response.body).to include("<link>http://custom.org/#{article.slug}</link>")
          expect(response.body).to include("<guid>http://custom.org/#{article.slug}</guid>") if feed_path == "/feed"
        end
      end
    end

    describe "custom page routing" do
      before do
        FeatureFlag.enable(:org_readme, FeatureFlag::Actor.new(organization))
      end

      after do
        FeatureFlag.disable(:org_readme, FeatureFlag::Actor.new(organization))
      end

      it "routes /p/:page_suffix to organization custom pages" do
        create(:page, organization: organization, slug: "#{organization.slug}/about", body_markdown: "About Us Content")

        get "http://custom.org/p/about"

        expect(response).to have_http_status(:success)
        expect(response.body).to include("About Us Content")
      end
    end

    describe "signed out redirection to custom domain" do
      it "redirects signed-out main-domain org profile and article requests to the custom domain with query params",
         :aggregate_failures do
        get "http://forem.com/#{organization.slug}"
        expect(response).to redirect_to("http://custom.org/")
        expect(response).to have_http_status(:found)

        get "http://forem.com/#{organization.slug}?ref=newsletter&page=2"
        expect(response).to redirect_to("http://custom.org/?ref=newsletter&page=2")
        expect(response).to have_http_status(:found)

        get "http://forem.com/#{organization.slug}/#{article.slug}"
        expect(response).to redirect_to("http://custom.org/#{article.slug}")
        expect(response).to have_http_status(:found)

        get "http://forem.com/#{organization.slug}/#{article.slug}?utm_source=twitter"
        expect(response).to redirect_to("http://custom.org/#{article.slug}?utm_source=twitter")
        expect(response).to have_http_status(:found)
      end

      it "does not redirect signed-in org profile or article requests and uses the custom domain as canonical link",
         :aggregate_failures do
        sign_in create(:user)

        get "http://forem.com/#{organization.slug}"
        expect(response).to have_http_status(:success)
        expect(response.body).to include('<link rel="canonical" href="http://custom.org" />')
        expect(response.body).to include('<meta property="og:url" content="http://custom.org" />')

        get "http://forem.com/#{organization.slug}/#{article.slug}"
        expect(response).to have_http_status(:success)
      end
    end
  end
end
