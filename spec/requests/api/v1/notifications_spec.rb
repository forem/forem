require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::Notifications" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let_it_be(:issuer_user_id) { SecureRandom.uuid }
  let_it_be(:identity_provider) { Authentication::Providers.available.first.to_s }
  let_it_be(:identity) { Identity.create!(user: user, provider: identity_provider, uid: issuer_user_id) }
  let_it_be(:notifiables) do
    Array.new(4) { create(:article, user: author, with_tags: false, with_main_image: false) }
  end
  let(:notifiable_pool) { notifiables.dup }
  let(:signing_key) { DelegatedAccessTestKeys.primary_key }
  let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:jwks_client) { instance_double(DelegatedAccess::JwksClient) }
  let(:delegated_config) do
    ActiveSupport::OrderedOptions.new.tap do |config|
      config.enabled = true
      config.issuer = "https://issuer.example.test"
      config.audience = "https://community.example.test"
      config.identity_provider = identity_provider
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

  def create_notification(recipient, read: false, subforem: nil)
    create(:notification, user: recipient, notifiable: notifiable_pool.shift, action: "Published", read: read)
      .tap { |notification| notification.update_column(:subforem_id, subforem&.id) }
  end

  before do
    jwk = JWT::JWK.new(signing_key.public_key, "active-key").export.transform_keys(&:to_s)
      .merge("use" => "sig", "alg" => "RS256")
    allow(Rails.application.config.x).to receive(:delegated_access).and_return(delegated_config)
    allow(jwks_client).to receive(:fetch).and_return({ "keys" => [jwk] }.to_json)
  end

  describe "GET /api/notifications/count" do
    it "returns the token owner's unread count", :aggregate_failures do
      2.times { create_notification(user) }
      create_notification(user, read: true)
      create_notification(other_user)

      get "/api/notifications/count", headers: bearer

      expect(controller).to be_a(Api::V1::NotificationsController)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("count" => 2)
    end

    it "counts unread notifications from every subforem" do
      first_subforem, second_subforem = create_list(:subforem, 2)
      create_notification(user, subforem: first_subforem)
      create_notification(user, subforem: second_subforem)
      create_notification(user, subforem: second_subforem, read: true)
      create_notification(user)

      get "/api/notifications/count", headers: bearer

      expect(Notification.where(user: user).unread.distinct.pluck(:subforem_id))
        .to contain_exactly(first_subforem.id, second_subforem.id, nil)
      expect(response.parsed_body).to eq("count" => 3)
    end

    it "takes the user from the owner claim, never from a parameter" do
      create_notification(other_user)

      get "/api/notifications/count", params: { user_id: other_user.id }, headers: bearer

      expect(response.parsed_body).to eq("count" => 0)
    end

    it "also accepts the user's own api-key" do
      create_notification(user)

      get "/api/notifications/count", headers: v1_headers.merge("api-key" => api_secret.secret)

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
  end
end
