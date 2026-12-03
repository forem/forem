require "rails_helper"

RSpec.describe "Api::V1::Notifications" do
  delegated_signing_key = OpenSSL::PKey::RSA.generate(2048)

  let(:signing_key) { delegated_signing_key }
  let(:user) { create(:user) }
  let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:issuer_user_id) { SecureRandom.uuid }
  let(:jwks_client) { instance_double(DelegatedAccess::JwksClient) }
  let(:delegated_config) do
    ActiveSupport::OrderedOptions.new.tap do |config|
      config.enabled = true
      config.issuer = "https://issuer.example.test"
      config.audience = "https://community.example.test"
      config.identity_provider = Authentication::Providers.available.first.to_s
      config.owner_claim = "https://issuer.example.test/claims/user_id"
      config.verifier = DelegatedAccess::Verifier.new(
        issuer: config.issuer, audience: config.audience, owner_claim: config.owner_claim,
        jwks_client: jwks_client, maximum_token_lifetime: 60, jwks_cache_lifetime: 60
      )
    end.freeze
  end
  let(:claims) do
    {
      "iss" => delegated_config.issuer,
      "aud" => delegated_config.audience,
      "sub" => issuer_user_id,
      "client_id" => "trusted-client",
      "scope" => "notifications:read",
      "iat" => Time.current.to_i,
      "nbf" => Time.current.to_i,
      "exp" => 30.seconds.from_now.to_i,
      "jti" => SecureRandom.uuid,
      delegated_config.owner_claim => user.id.to_s
    }
  end

  def bearer(token_claims = claims)
    token = JWT.encode(token_claims, signing_key, "RS256", { kid: "active-key", typ: "at+jwt" })
    v1_headers.merge("Authorization" => "Bearer #{token}")
  end

  def create_notification(recipient, read: false)
    create(:notification, user: recipient, notifiable: create(:article), action: "Published", read: read)
  end

  before do
    jwk = JWT::JWK.new(signing_key.public_key, "active-key").export.transform_keys(&:to_s)
      .merge("use" => "sig", "alg" => "RS256")
    Identity.create!(user: user, provider: delegated_config.identity_provider, uid: issuer_user_id)
    allow(Rails.application.config.x).to receive(:delegated_access).and_return(delegated_config)
    allow(jwks_client).to receive(:fetch).and_return({ "keys" => [jwk] }.to_json)
  end

  describe "GET /api/notifications/count" do
    it "returns the token owner's unread count" do
      2.times { create_notification(user) }
      create_notification(user, read: true)
      create_notification(create(:user))

      get "/api/notifications/count", headers: bearer

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("count" => 2)
    end

    it "matches the navigation bell's /notifications/counts" do
      create_notification(user)
      create_notification(user, read: true)
      Notifications::ExternalNotifications::Send.call(user_ids: [user.id], title: "Hi", body_markdown: "Hello")
      sign_in user
      get "/notifications/counts"
      bell_count = response.body.to_i
      sign_out user

      get "/api/notifications/count", headers: bearer

      expect(bell_count).to eq(2)
      expect(response.parsed_body["count"]).to eq(bell_count)
    end

    it "takes the user from the owner claim, never from a parameter" do
      other = create(:user)
      create_notification(other)

      get "/api/notifications/count", params: { user_id: other.id }, headers: bearer

      expect(response.parsed_body).to eq("count" => 0)
    end

    it "also accepts the user's own api-key" do
      create_notification(user)

      get "/api/notifications/count", headers: v1_headers.merge("api-key" => create(:api_secret, user: user).secret)

      expect(response.parsed_body).to eq("count" => 1)
    end

    it "rejects an expired token" do
      expired = claims.merge("iat" => 2.minutes.ago.to_i, "nbf" => 2.minutes.ago.to_i, "exp" => 90.seconds.ago.to_i)

      get "/api/notifications/count", headers: bearer(expired)

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a token for another audience" do
      get "/api/notifications/count", headers: bearer(claims.merge("aud" => "https://other.example.test"))

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a token whose owner is unknown" do
      get "/api/notifications/count", headers: bearer(claims.merge(delegated_config.owner_claim => "999999999"))

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a token whose subject isn't linked to the owner" do
      get "/api/notifications/count", headers: bearer(claims.merge("sub" => SecureRandom.uuid))

      expect(response).to have_http_status(:unauthorized)
    end

    it "leaves scope authorization to the issuer, as every delegated endpoint does" do
      get "/api/notifications/count", headers: bearer(claims.except("scope"))

      expect(response).to have_http_status(:ok)
    end

    it "rejects a request without credentials" do
      get "/api/notifications/count", headers: v1_headers

      expect(response).to have_http_status(:unauthorized)
    end

    it "is not routed for V0 callers, who fall through to a page lookup" do
      expect { get "/api/notifications/count", headers: bearer.except("Accept") }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
