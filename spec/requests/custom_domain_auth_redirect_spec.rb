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

      it "includes redirect_uri pointing to the main domain article on top nav and signup modal links",
         :aggregate_failures do
        get "http://blog.mlh.com/hackathon-guide?comments_sort=top&utm_source=newsletter&token=secret"

        expect(response).to have_http_status(:ok)
        doc = Nokogiri::HTML(response.body)
        top_nav_uris = doc.css("#authentication-top-nav-actions a").map { |a| URI.parse(a["href"]) }
        modal_uris = doc.css("#global-signup-modal .authentication-modal__actions a").map { |a| URI.parse(a["href"]) }

        expect(top_nav_uris.size).to eq(2)
        expect(modal_uris.size).to eq(2)
        (top_nav_uris + modal_uris).each do |uri|
          expect("#{uri.scheme}://#{uri.host}#{uri.path}").to eq("http://forem.com/enter")
          redirect_uri = Rack::Utils.parse_nested_query(uri.query)["redirect_uri"]
          expect(redirect_uri).to eq("/mlh/hackathon-guide?comments_sort=top")
        end
      end

      it "preserves redirect_uri on signup modal links when article belongs to a subforem", :aggregate_failures do
        subforem = create(:subforem, domain: "sub.forem.com")
        article.update!(subforem_id: subforem.id)
        allow(Subforem).to receive(:disabled_by_env?).and_return(false)
        allow(Subforem).to receive(:cached_root_domain).and_return("forem.com")

        get "http://blog.mlh.com/hackathon-guide"

        expect(response).to have_http_status(:ok)
        doc = Nokogiri::HTML(response.body)
        modal_uris = doc.css("#global-signup-modal .authentication-modal__actions a").map { |a| URI.parse(a["href"]) }
        expect(modal_uris.size).to eq(2)
        modal_uris.each do |uri|
          expect("#{uri.scheme}://#{uri.host}#{uri.path}").to eq("http://forem.com/enter")
          query = Rack::Utils.parse_nested_query(uri.query)
          expect(query["redirect_uri"]).to eq("/mlh/hackathon-guide")
          expect(query["signup_subforem"]).to eq(subforem.id.to_s)
        end
      end

      it "maps an article whose slug matches the organization slug to /:org_slug/:slug", :aggregate_failures do
        create(:article, organization: organization, user: user, slug: "mlh", title: "About MLH")

        get "http://blog.mlh.com/mlh"

        expect(response).to have_http_status(:ok)
        doc = Nokogiri::HTML(response.body)
        modal_uri = URI.parse(doc.at_css("#global-signup-modal .authentication-modal__actions a")["href"])
        expect(Rack::Utils.parse_nested_query(modal_uri.query)["redirect_uri"]).to eq("/mlh/mlh")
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
    end
  end

  describe "CORS and CSP for custom organization domains" do
    it "allows custom organization domain in CORS headers for AuthPassController" do
      token = JWT.encode({ user_id: user.id, exp: 5.minutes.from_now.to_i }, Rails.application.secret_key_base)

      post "/auth_pass/token_login",
           params: { token: token }.to_json,
           headers: { "Origin" => "https://blog.mlh.com", "Content-Type" => "application/json" }

      expect(response.headers["Access-Control-Allow-Origin"]).to eq("https://blog.mlh.com")
      expect(response.headers["Access-Control-Allow-Credentials"]).to eq("true")
    end

    it "sets dynamic per-request CSP frame-ancestors for valid custom domain on iframe endpoint" do
      get "http://forem.com/auth_pass/iframe?passed_domain=https://blog.mlh.com"

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self' https://blog.mlh.com")
    end

    it "does not include unauthorized origin in dynamic CSP on iframe endpoint" do
      get "http://forem.com/auth_pass/iframe?passed_domain=https://unauthorized-domain.com"

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self'")
      expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
    end
  end
end
