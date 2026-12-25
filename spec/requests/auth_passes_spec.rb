# spec/requests/auth_pass_spec.rb
require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "AuthPassController" do
  before_all { RequestStore.clear! }

  let_it_be(:allowed_domain) { "the-other-domain.com" }
  let_it_be(:allowed_subforem) { create(:subforem, domain: allowed_domain) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:custom_org) { create(:organization, custom_domain: "blog.myorg.com") }

  let(:allowed_origin) { "https://#{allowed_domain}" }

  # Helper method to generate a valid token bound to an origin
  def generate_auth_token(user, target_origin: allowed_origin)
    Authentication::AuthToken.encode_auth_pass(user, target_origin: target_origin)
  end

  # Helper method to generate an expired token
  def generate_expired_auth_token(user, target_origin: allowed_origin)
    payload = {
      user_id: user.id,
      exp: 5.minutes.ago.to_i,
      iat: 10.minutes.ago.to_i,
      jti: SecureRandom.uuid,
      purpose: Authentication::AuthToken::AUTH_PASS_PURPOSE,
      salt: Authentication::AuthToken.salt_fingerprint(user),
      aud: target_origin
    }
    secret = Rails.application.key_generator.generate_key(Authentication::AuthToken::AUTH_PASS_KEY_SALT, 32)
    JWT.encode(payload, secret, "HS256")
  end

  # Helper method to parse JSON responses
  def json_response
    response.parsed_body
  end

  describe "POST /auth_pass/token_login" do
    let(:token_login_url) { "#{allowed_origin}/auth_pass/token_login" }
    let(:request_headers) do
      {
        "Origin" => allowed_origin,
        "Sec-Fetch-Site" => "same-origin",
        "Content-Type" => "application/json"
      }
    end

    before do
      allow(Settings::General).to receive(:app_domain).and_return("forem.com")
    end

    context "with a valid token and matching same-origin first-party request" do
      it "authenticates the user, sets the remember_user_token cookie, and returns success: true",
         :aggregate_failures do
        token = generate_auth_token(user)

        post token_login_url, params: { token: token }.to_json, headers: request_headers

        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(response.content_type).to include("application/json")
        expect(json_response["success"]).to be true
        expect(response.headers["Access-Control-Allow-Origin"]).to eq(allowed_origin)
        expect(response.headers["Access-Control-Allow-Credentials"]).to eq("true")

        # Verify the remember_user_token cookie is set
        cookie = response.cookies["remember_user_token"]
        expect(cookie).not_to be_nil

        # Decode the value of the cookie to verify its structure
        cookie_parts = cookie.split("--")
        expect(cookie_parts.size).to eq(2)
      end
    end

    context "with an invalid token" do
      it "returns success: false with 'Invalid or expired token' error" do
        post token_login_url, params: { token: "invalid_token" }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(json_response["error"]).to eq("Invalid or expired token")
      end
    end

    context "with an expired token" do
      it "returns success: false with 'Invalid or expired token' error" do
        token = generate_expired_auth_token(user)

        post token_login_url, params: { token: token }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(json_response["error"]).to eq("Invalid or expired token")
      end
    end

    context "with an unauthorized or mismatched request origin" do
      it "rejects an unauthorized Origin header without setting CORS headers or cookies" do
        token = generate_auth_token(user)
        unauthorized_headers = request_headers.merge("Origin" => "https://unauthorized-domain.com")

        post token_login_url, params: { token: token }.to_json, headers: unauthorized_headers

        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
        expect(response.headers["Access-Control-Allow-Credentials"]).to be_nil
        expect(response.cookies["remember_user_token"]).to be_nil
      end

      it "rejects a cross-origin Origin header even from another first-party domain" do
        token = generate_auth_token(user)
        cross_origin_headers = request_headers.merge("Origin" => "https://forem.com")

        post token_login_url, params: { token: token }.to_json, headers: cross_origin_headers

        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
        expect(response.cookies["remember_user_token"]).to be_nil
      end

      it "rejects a null Origin header" do
        token = generate_auth_token(user)
        null_origin_headers = request_headers.merge("Origin" => "null")

        post token_login_url, params: { token: token }.to_json, headers: null_origin_headers

        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
        expect(response.cookies["remember_user_token"]).to be_nil
      end

      it "rejects a cross-site Sec-Fetch-Site header" do
        token = generate_auth_token(user)
        cross_site_headers = request_headers.merge("Sec-Fetch-Site" => "cross-site")

        post token_login_url, params: { token: token }.to_json, headers: cross_site_headers

        expect(response).to have_http_status(:unauthorized)
        expect(response.cookies["remember_user_token"]).to be_nil
      end

      it "rejects a cross-origin Referer when Origin is absent" do
        token = generate_auth_token(user)

        post token_login_url,
             params: { token: token }.to_json,
             headers: { "Referer" => "https://evil.example/page", "Content-Type" => "application/json" }

        expect(response).to have_http_status(:unauthorized)
        expect(response.cookies["remember_user_token"]).to be_nil
      end

      it "rejects requests targeting an unauthorized host" do
        token = generate_auth_token(user, target_origin: "https://unauthorized-domain.com")

        post "https://unauthorized-domain.com/auth_pass/token_login",
             params: { token: token }.to_json,
             headers: { "Origin" => "https://unauthorized-domain.com", "Content-Type" => "application/json" }

        expect(response).to have_http_status(:unauthorized)
        expect(response.cookies["remember_user_token"]).to be_nil
      end
    end

    context "with token audience (origin) binding" do
      let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

      before do
        allow(Rails).to receive(:cache).and_return(memory_store)
      end

      it "rejects a token issued for a different origin without burning its jti" do
        token = generate_auth_token(user, target_origin: allowed_origin)

        post "https://forem.com/auth_pass/token_login",
             params: { token: token }.to_json,
             headers: { "Origin" => "https://forem.com", "Content-Type" => "application/json" }

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(response.cookies["remember_user_token"]).to be_nil

        # Still redeemable on the origin it was actually issued for
        post token_login_url, params: { token: token }.to_json, headers: request_headers
        expect(response).to have_http_status(:ok)
        expect(json_response["success"]).to be true
      end

      it "rejects an auth_pass token that lacks an aud claim" do
        now = Time.current.to_i
        secret = Rails.application.key_generator.generate_key(Authentication::AuthToken::AUTH_PASS_KEY_SALT, 32)
        unbound_token = JWT.encode(
          {
            user_id: user.id,
            exp: now + 5.minutes.to_i,
            iat: now,
            jti: SecureRandom.uuid,
            purpose: Authentication::AuthToken::AUTH_PASS_PURPOSE,
            salt: Authentication::AuthToken.salt_fingerprint(user)
          },
          secret,
          "HS256",
        )

        post token_login_url, params: { token: unbound_token }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(response.cookies["remember_user_token"]).to be_nil
      end

      it "raises ArgumentError if encode_auth_pass is called with a blank or invalid target_origin" do
        expect { Authentication::AuthToken.encode_auth_pass(user, target_origin: "") }.to raise_error(ArgumentError)
        expect { Authentication::AuthToken.encode_auth_pass(user, target_origin: "javascript:alert(1)") }
          .to raise_error(ArgumentError)
      end
    end

    context "with a mobile API token" do
      it "rejects a 30-day mobile JWT signed with secret_key_base" do
        mobile_token = Authentication::AuthToken.encode_mobile_api(user)

        post token_login_url, params: { token: mobile_token }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(response.cookies["remember_user_token"]).to be_nil
      end

      it "rejects a legacy unpurposed JWT signed with secret_key_base" do
        legacy_token = JWT.encode({ user_id: user.id, exp: 30.days.from_now.to_i }, Rails.application.secret_key_base)

        post token_login_url, params: { token: legacy_token }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(response.cookies["remember_user_token"]).to be_nil
      end
    end

    context "when replaying an already-used auth_pass token" do
      let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

      before do
        allow(Rails).to receive(:cache).and_return(memory_store)
      end

      it "accepts the token once and rejects subsequent replays" do
        token = generate_auth_token(user)

        post token_login_url, params: { token: token }.to_json, headers: request_headers
        expect(response).to have_http_status(:ok)

        post token_login_url, params: { token: token }.to_json, headers: request_headers
        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
      end
    end

    context "when the user changes their password after token issuance" do
      it "rejects the previously issued token" do
        token = generate_auth_token(user)
        user.update!(password: "NewSecurePassword123!", password_confirmation: "NewSecurePassword123!")

        post token_login_url, params: { token: token }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(response.cookies["remember_user_token"]).to be_nil
      end
    end

    context "when the user signs out after token issuance" do
      let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

      before do
        allow(Rails).to receive(:cache).and_return(memory_store)
      end

      it "rejects the previously issued token even if current_sign_in_at is later restored" do
        token = generate_auth_token(user)
        Authentication::AuthToken.revoke_for_user!(user.id)
        user.update_columns(current_sign_in_at: Time.current)

        post token_login_url, params: { token: token }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(response.cookies["remember_user_token"]).to be_nil
      end
    end

    context "when the user account is locked" do
      it "rejects the token" do
        token = generate_auth_token(user)
        user.update_column(:locked_at, Time.current)

        post token_login_url, params: { token: token }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
        expect(response.cookies["remember_user_token"]).to be_nil
      end
    end

    context "with an oversized exp claim on an auth_pass token" do
      it "rejects tokens exceeding the 5-minute TTL bound" do
        now = Time.current.to_i
        secret = Rails.application.key_generator.generate_key(Authentication::AuthToken::AUTH_PASS_KEY_SALT, 32)
        oversized_token = JWT.encode(
          {
            user_id: user.id,
            exp: now + 30.days.to_i,
            iat: now,
            jti: SecureRandom.uuid,
            purpose: Authentication::AuthToken::AUTH_PASS_PURPOSE,
            salt: Authentication::AuthToken.salt_fingerprint(user),
            aud: allowed_origin
          },
          secret,
          "HS256",
        )

        post token_login_url, params: { token: oversized_token }.to_json, headers: request_headers

        expect(response).to have_http_status(:unauthorized)
        expect(json_response["success"]).to be false
      end
    end
  end

  describe "GET /auth_pass/iframe" do
    before do
      allow(Settings::General).to receive(:app_domain).and_return("forem.com")
    end

    context "when requested on an unauthorized host" do
      it "returns 401 unauthorized" do
        host! "unauthorized-domain.com"
        get "/auth_pass/iframe"

        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to eq("Unauthorized")
      end
    end

    context "when user is signed in" do
      before do
        sign_in user
      end

      it "renders the iframe view with authentication token scoped to same-origin" do
        host! "forem.com"
        get "/auth_pass/iframe"

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self'")
        expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(response.body).to include("authenticated: true")
        expect(response.body).to include('window.parent.postMessage(data, "http://forem.com")')
        expect(response.body).not_to include("postMessage(data, '*')")
      end

      it "scopes postMessage, CSP frame-ancestors, and token aud to an allowed subforem origin",
         :aggregate_failures do
        host! "forem.com"
        get "/auth_pass/iframe", params: { passed_domain: allowed_origin }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self' #{allowed_origin}")
        expect(response.headers["X-Frame-Options"]).to be_nil
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
        expect(response.body).to include("authenticated: true")
        expect(response.body).to include(%(window.parent.postMessage(data, "#{allowed_origin}")))
        expect(response.body).not_to include("postMessage(data, '*')")

        auth_pass_token = response.body[/token:\s*'([^']+)'/, 1]
        decoded = Authentication::AuthToken.decode_auth_pass(auth_pass_token, expected_origin: allowed_origin)
        expect(decoded).to be_present
        expect(decoded["aud"]).to eq(allowed_origin)
        expect(
          Authentication::AuthToken.decode_auth_pass(auth_pass_token, expected_origin: "https://forem.com"),
        ).to be_nil
      end

      it "rejects http:// passed_domain on HTTPS iframe requests" do
        get "https://forem.com/auth_pass/iframe", params: { passed_domain: "http://#{allowed_domain}" }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self'")
        expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
        expect(response.body).to eq("<html><body></body></html>")
        expect(response.body).not_to include("token")
      end

      it "safely handles non-string passed_domain query parameters" do
        host! "forem.com"
        get "/auth_pass/iframe?passed_domain[]=https://evil.example"

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq("<html><body></body></html>")
        expect(response.body).not_to include("token")
      end

      it "does not emit a token or allow framing for an unauthorized passed_domain" do
        host! "forem.com"
        get "/auth_pass/iframe", params: { passed_domain: "https://evil.example" }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self'")
        expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
        expect(response.body).to eq("<html><body></body></html>")
        expect(response.body).not_to include("token")
      end

      it "does not emit a token or allow framing for an unauthorized Referer" do
        host! "forem.com"
        get "/auth_pass/iframe", headers: { "Referer" => "https://evil.example/landing" }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self'")
        expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
        expect(response.body).to eq("<html><body></body></html>")
        expect(response.body).not_to include("token")
      end

      it "does not set CORS headers on GET /auth_pass/iframe even for an allowed subforem Origin" do
        host! "forem.com"
        get "/auth_pass/iframe", headers: { "Origin" => allowed_origin }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
        expect(response.headers["Access-Control-Allow-Credentials"]).to be_nil
      end

      it "does not emit mobileToken for standard browser user agents" do
        host! "forem.com"
        get "/auth_pass/iframe", headers: { "User-Agent" => "Mozilla/5.0" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("token:")
        expect(response.body).not_to include("mobileToken:")
      end

      it "emits a separate mobile_api mobileToken alongside the auth_pass token for same-origin ForemWebView/1",
         :aggregate_failures do
        host! "forem.com"
        get "/auth_pass/iframe",
            params: { passed_domain: "http://forem.com" },
            headers: { "User-Agent" => "ForemWebView/1" }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self'")
        expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
        auth_pass_token = response.body[/token:\s*'([^']+)'/, 1]
        mobile_token = response.body[/mobileToken:\s*'([^']+)'/, 1]

        expect(auth_pass_token).to be_present
        expect(mobile_token).to be_present
        expect(mobile_token).not_to eq(auth_pass_token)

        expect(Authentication::AuthToken.decode_auth_pass(auth_pass_token)["purpose"]).to eq("auth_pass")
        expect(Authentication::AuthToken.decode_auth_pass(mobile_token)).to be_nil

        decoded_mobile = JWT.decode(mobile_token, Rails.application.secret_key_base, true, algorithm: "HS256")[0]
        expect(decoded_mobile["purpose"]).to eq("mobile_api")
        expect(decoded_mobile["user_id"]).to eq(user.id)
      end

      it "does not emit mobileToken for cross-origin ForemWebView/1 requests" do
        host! "forem.com"
        get "/auth_pass/iframe",
            params: { passed_domain: allowed_origin },
            headers: { "User-Agent" => "ForemWebView/1" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("token:")
        expect(response.body).not_to include("mobileToken:")
      end

      it "does not emit a token when the user account is locked" do
        user.update_column(:locked_at, Time.current)
        host! "forem.com"
        get "/auth_pass/iframe"

        expect(response.body).not_to include("token:")
        expect(response.body).not_to include("authenticated: true")
      end
    end

    context "when user is not signed in" do
      it "renders empty html with status ok" do
        host! "forem.com"
        get "/auth_pass/iframe"

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq("<html><body></body></html>")
      end
    end

    context "with passed_domain from an enabled custom organization domain" do
      let(:organization) { custom_org }

      before do
        FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(organization))
      end

      it "sets CSP frame-ancestors header with the passed custom domain" do
        host! "forem.com"
        get "/auth_pass/iframe", params: { passed_domain: "https://blog.myorg.com" }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self' https://blog.myorg.com")
      end

      it "never emits a sign-in token or mobileToken to an organization custom domain", :aggregate_failures do
        sign_in user
        host! "forem.com"
        get "/auth_pass/iframe",
            params: { passed_domain: "https://blog.myorg.com" },
            headers: { "User-Agent" => "ForemWebView/1", "Origin" => "https://blog.myorg.com" }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).to eq("frame-ancestors 'self' https://blog.myorg.com")
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
        expect(response.headers["Access-Control-Allow-Credentials"]).to be_nil
        expect(response.body).to include("authenticated: true")
        expect(response.body).to include('window.parent.postMessage(data, "https://blog.myorg.com")')
        expect(response.body).not_to include("token:")
        expect(response.body).not_to include("mobileToken:")
      end

      it "never emits a sign-in token when Origin is a custom domain without passed_domain or Referer",
         :aggregate_failures do
        sign_in user
        host! "forem.com"
        get "/auth_pass/iframe", headers: { "Origin" => "https://blog.myorg.com" }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
        expect(response.headers["Access-Control-Allow-Credentials"]).to be_nil
        expect(response.body).to include("authenticated: true")
        expect(response.body).not_to include("token:")
        expect(response.body).not_to include("mobileToken:")
      end
    end

    context "with passed_domain from a disabled custom organization domain" do
      let(:organization) { custom_org }

      before do
        FeatureFlag.disable(:org_custom_domain, FeatureFlag::Actor.new(organization))
      end

      it "does not set CSP frame-ancestors for the custom domain" do
        host! "forem.com"
        get "/auth_pass/iframe", params: { passed_domain: "https://blog.myorg.com" }

        expect(response).to have_http_status(:ok)
        expect(response.headers["Content-Security-Policy"]).not_to include("blog.myorg.com")
      end
    end
  end
end
