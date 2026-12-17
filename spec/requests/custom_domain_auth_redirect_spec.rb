require "rails_helper"

RSpec.describe "Custom Domain Iframe Auth Redirect", type: :request do
  let!(:organization) { create(:organization, slug: "mlh", custom_domain: "blog.mlh.com") }
  let(:user) { create(:user) }
  let!(:article) { create(:article, organization: organization, user: user, slug: "hackathon-guide", title: "Hackathon Guide") }

  before do
    allow(Settings::General).to receive(:app_domain).and_return("forem.com")
    FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(organization))
    MemoryFirstCache.delete("org_custom_domain_id:#{organization.custom_domain}")
  end

  describe "rendered auth iframe script on custom domains" do
    context "when viewing custom domain root" do
      it "renders redirect script pointing to organization main domain profile" do
        get "http://blog.mlh.com/"

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("auth_pass/iframe")
        expect(response.body).to include("http://forem.com/auth_pass/iframe")
        expect(response.body).to include("var redirectUrl = 'http://forem.com/mlh'")
        expect(response.body).to include("window.location.replace(redirectUrl)")
      end

      it "preserves query parameters in redirect script" do
        get "http://blog.mlh.com/?sort=top&page=2"

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("var redirectUrl = 'http://forem.com/mlh?sort=top&page=2'")
        expect(response.body).to include("window.location.replace(redirectUrl)")
      end
    end

    context "when viewing custom domain article show" do
      it "renders redirect script pointing to main domain article URL" do
        get "http://blog.mlh.com/hackathon-guide"

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("http://forem.com/auth_pass/iframe")
        expect(response.body).to include("var redirectUrl = 'http://forem.com/mlh/hackathon-guide'")
        expect(response.body).to include("window.location.replace(redirectUrl)")
      end

      it "includes redirect_uri on top nav links and keeps signup modal links relative for fragment caching",
         :aggregate_failures do
        get "http://blog.mlh.com/hackathon-guide?comments_sort=top&utm_source=newsletter&token=secret"

        expect(response).to have_http_status(:ok)
        doc = Nokogiri::HTML(response.body)
        top_nav_uris = doc.css("#authentication-top-nav-actions a").map { |a| URI.parse(a["href"]) }
        modal_uris = doc.css("#global-signup-modal .authentication-modal__actions a").map { |a| URI.parse(a["href"]) }

        expect(top_nav_uris.size).to eq(2)
        top_nav_uris.each do |uri|
          expect("#{uri.scheme}://#{uri.host}#{uri.path}").to eq("http://forem.com/enter")
          redirect_uri = Rack::Utils.parse_nested_query(uri.query)["redirect_uri"]
          expect(redirect_uri).to eq("/mlh/hackathon-guide?comments_sort=top")
        end

        expect(modal_uris.size).to eq(2)
        modal_uris.each do |uri|
          expect(uri.host).to be_nil
          expect(uri.path).to eq("/enter")
          expect(Rack::Utils.parse_nested_query(uri.query)).not_to have_key("redirect_uri")
        end
      end

      it "routes signup modal links through custom-domain /enter without leaking paths across cached fragments",
         :aggregate_failures do
        subforem = create(:subforem, domain: "sub.forem.com")
        article.update!(subforem_id: subforem.id)
        second_article = create(
          :article, organization: organization, user: user, subforem_id: subforem.id,
                    slug: "second-guide", title: "Second Guide"
        )
        allow(Subforem).to receive_messages(disabled_by_env?: false, cached_root_domain: "forem.com")
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        MemoryFirstCache.clear
        previous_caching = ActionController::Base.perform_caching
        ActionController::Base.perform_caching = true

        begin
          get "http://blog.mlh.com/hackathon-guide"
          expect(response).to have_http_status(:ok)

          get "http://blog.mlh.com/second-guide"
          expect(response).to have_http_status(:ok)
          doc = Nokogiri::HTML(response.body)
          modal_hrefs = doc.css("#global-signup-modal .authentication-modal__actions a").pluck("href")
          expect(modal_hrefs.size).to eq(2)
          modal_hrefs.each do |href|
            uri = URI.parse(href)
            expect(uri.host).to be_nil
            expect(uri.path).to eq("/enter")
            query = Rack::Utils.parse_nested_query(uri.query)
            expect(query["signup_subforem"]).to eq(subforem.id.to_s)
            expect(query).not_to have_key("redirect_uri")
          end

          get "http://blog.mlh.com#{modal_hrefs.first}",
              headers: { "Referer" => "http://blog.mlh.com/#{second_article.slug}" }
          expect(response).to have_http_status(:found)
          redirect_uri = URI.parse(response.location)
          expect("#{redirect_uri.scheme}://#{redirect_uri.host}#{redirect_uri.path}").to eq("http://forem.com/enter")
          query = Rack::Utils.parse_nested_query(redirect_uri.query)
          expect(query["redirect_uri"]).to eq("/mlh/#{second_article.slug}")
          expect(query["signup_subforem"]).to eq(subforem.id.to_s)
        ensure
          ActionController::Base.perform_caching = previous_caching
          MemoryFirstCache.clear
        end
      end

      it "maps an article whose slug matches the organization slug to /:org_slug/:slug", :aggregate_failures do
        create(:article, organization: organization, user: user, slug: "mlh", title: "About MLH")

        get "http://blog.mlh.com/mlh"

        expect(response).to have_http_status(:ok)
        doc = Nokogiri::HTML(response.body)
        top_nav_uri = URI.parse(doc.at_css("#authentication-top-nav-actions a")["href"])
        expect(Rack::Utils.parse_nested_query(top_nav_uri.query)["redirect_uri"]).to eq("/mlh/mlh")

        get "http://blog.mlh.com/enter", headers: { "Referer" => "http://blog.mlh.com/mlh" }
        expect(response).to redirect_to("http://forem.com/enter?redirect_uri=%2Fmlh%2Fmlh")
      end
    end

    context "when clicking /enter from a custom domain article (e.g. login modal)" do
      it "redirects to main domain /enter with filtered redirect_uri from same-host referer and no-store headers",
         :aggregate_failures do
        referer = "http://blog.mlh.com/hackathon-guide?comments_sort=top&utm_source=newsletter&token=secret"
        get "http://blog.mlh.com/enter?state=new-user", headers: { "Referer" => referer }

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to(
          "http://forem.com/enter?redirect_uri=%2Fmlh%2Fhackathon-guide%3Fcomments_sort%3Dtop&state=new-user",
        )
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
      end

      it "drops conflicting referrer query parameters instead of raising when redirecting /enter",
         :aggregate_failures do
        referer = "http://blog.mlh.com/hackathon-guide?sort=top&sort[]=latest"
        get "http://blog.mlh.com/enter", headers: { "Referer" => referer }

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("http://forem.com/enter?redirect_uri=%2Fmlh%2Fhackathon-guide")
      end

      it "does not attach redirect_uri when referer is from another host and still returns 302", :aggregate_failures do
        get "http://blog.mlh.com/enter",
            headers: { "Referer" => "https://evil.example.com/hackathon-guide" }

        expect(response).to have_http_status(:found)
        expect(response).to redirect_to("http://forem.com/enter")
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
      end

      it "lands an already-signed-in user back on the main domain article instead of the homepage",
         :aggregate_failures do
        get "http://blog.mlh.com/enter",
            headers: { "Referer" => "http://blog.mlh.com/hackathon-guide" }

        expect(response).to redirect_to("http://forem.com/enter?redirect_uri=%2Fmlh%2Fhackathon-guide")

        sign_in user
        get response.location

        expect(response).to redirect_to("/mlh/hackathon-guide")
      end
    end

    context "when viewing custom domain custom page" do
      let!(:custom_page) { create(:page, organization: organization, slug: "#{organization.slug}/about", body_markdown: "About MLH") }

      before do
        FeatureFlag.enable(:org_readme, FeatureFlag::Actor.new(organization))
      end

      it "renders redirect script pointing to main domain custom page URL" do
        get "http://blog.mlh.com/p/about"

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("http://forem.com/auth_pass/iframe")
        expect(response.body).to include("var redirectUrl = 'http://forem.com/mlh/p/about'")
        expect(response.body).to include("window.location.replace(redirectUrl)")
      end

      it "maps clean page aliases to /:org_slug/p/:slug while preserving article precedence", :aggregate_failures do
        get "http://blog.mlh.com/about"

        expect(response).to have_http_status(:ok)
        doc = Nokogiri::HTML(response.body)
        top_nav_uri = URI.parse(doc.at_css("#authentication-top-nav-actions a")["href"])
        expect(Rack::Utils.parse_nested_query(top_nav_uri.query)["redirect_uri"]).to eq("/mlh/p/about")
        expect(response.body).to include("var redirectUrl = 'http://forem.com/mlh/p/about'")

        get "http://blog.mlh.com/enter", headers: { "Referer" => "http://blog.mlh.com/about" }
        expect(response).to redirect_to("http://forem.com/enter?redirect_uri=%2Fmlh%2Fp%2Fabout")

        create(:article, organization: organization, user: user, slug: "about", title: "About Article")
        get "http://blog.mlh.com/enter", headers: { "Referer" => "http://blog.mlh.com/about" }
        expect(response).to redirect_to("http://forem.com/enter?redirect_uri=%2Fmlh%2Fabout")
      end
    end
  end

  describe "CORS, CSP, and token isolation for custom organization domains" do
    it "does not allow custom organization domain in CORS headers or token_login" do
      token = Authentication::AuthToken.encode_auth_pass(user, target_origin: "http://forem.com")

      post "http://forem.com/auth_pass/token_login",
           params: { token: token }.to_json,
           headers: { "Origin" => "https://blog.mlh.com", "Content-Type" => "application/json" }

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
      expect(response.headers["Access-Control-Allow-Credentials"]).to be_nil
      expect(response.cookies["remember_user_token"]).to be_nil
    end

    it "rejects token_login requests sent directly to a custom organization domain host" do
      token = Authentication::AuthToken.encode_auth_pass(user, target_origin: "http://blog.mlh.com")

      post "http://blog.mlh.com/auth_pass/token_login",
           params: { token: token }.to_json,
           headers: { "Origin" => "http://blog.mlh.com", "Content-Type" => "application/json" }

      expect(response).to have_http_status(:unauthorized)
      expect(response.cookies["remember_user_token"]).to be_nil
    end

    it "sets dynamic per-request CSP frame-ancestors and emits only authenticated status without tokens" do
      sign_in user

      get "http://forem.com/auth_pass/iframe?passed_domain=https://blog.mlh.com",
          headers: { "Origin" => "https://blog.mlh.com", "User-Agent" => "ForemWebView/1" }

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self' https://blog.mlh.com")
      expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
      expect(response.headers["Access-Control-Allow-Credentials"]).to be_nil
      expect(response.body).to include("authenticated: true")
      expect(response.body).to include('window.parent.postMessage(data, "https://blog.mlh.com")')
      expect(response.body).not_to include("token:")
      expect(response.body).not_to include("mobileToken:")
    end

    it "does not include unauthorized origin in dynamic CSP on iframe endpoint" do
      get "http://forem.com/auth_pass/iframe?passed_domain=https://unauthorized-domain.com"

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self'")
      expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
    end
  end
end
