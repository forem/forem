require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::Users" do
  let_it_be(:api_secret_user, refind: true) do
    RequestStore.clear!
    create(:user, profile_image: nil)
  end
  let_it_be(:api_secret) { create(:api_secret, user: api_secret_user) }
  let_it_be(:super_admin_user, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:super_admin_secret) { create(:api_secret, user: super_admin_user) }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:auth_headers) { headers.merge({ "api-key" => api_secret.secret }) }
  let(:listener) { :admin_api }

  describe "GET /api/users/:id" do
    let_it_be(:user, refind: true) do
      create(:user,
             profile_image: "",
             _skip_creating_profile: true,
             profile: create(:profile, summary: "Something something"))
    end

    it "returns 404 for missing or unregistered users and 401 when the instance is private", :aggregate_failures do
      get api_user_path("invalid-id"), headers: headers
      expect(response).to have_http_status(:not_found)

      get api_user_path("by_username"), params: { url: "invalid-username" }, headers: headers
      expect(response).to have_http_status(:not_found)

      allow(Settings::UserExperience).to receive(:public).and_return(false)
      get api_user_path("by_username"), params: { url: user.username }, headers: headers
      expect(response).to have_http_status(:unauthorized)

      allow(Settings::UserExperience).to receive(:public).and_return(true)
      user.update_column(:registered, false)
      get api_user_path(user.id), headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "returns the user payload by id and username with badge_ids, email visibility, and no extra queries",
       :aggregate_failures do
      achievement = create(:badge_achievement, user: user)

      get api_user_path(user.id), headers: headers
      expect(response).to have_http_status(:ok)
      response_user = response.parsed_body

      expect(response_user["type_of"]).to eq("user")
      %w[id username name twitter_username github_username].each do |attr|
        expect(response_user[attr]).to eq(user.public_send(attr))
      end
      %w[summary website_url location].each do |attr|
        expect(response_user[attr]).to eq(user.profile.public_send(attr))
      end
      expect(response_user["joined_at"]).to eq(user.created_at.strftime("%b %e, %Y"))
      expect(response_user["profile_image"]).to eq(user.profile_image_url_for(length: 320))
      expect(response_user["badge_ids"]).to eq([achievement.badge_id])
      expect(response_user.key?("followers_count")).to be false

      get api_user_path("by_username"), params: { url: user.username }, headers: auth_headers
      expect(response).to have_http_status(:ok)
      response_user = response.parsed_body
      expect(response_user["badge_ids"]).to eq([achievement.badge_id])
      expect(response_user.key?("email")).to be true
      expect(response_user["email"]).to be_nil

      user.setting.update_column(:display_email_on_profile, true)

      get api_user_path("by_username"), params: { url: user.username }, headers: headers
      response_user = response.parsed_body
      expect(response_user).to have_key("email")
      expect(response_user["email"]).to be_nil

      queries = []
      callback = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get api_user_path("by_username"), params: { url: user.username }, headers: auth_headers
      end

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["email"]).to eq(user.email)
      expect(queries.grep(/FROM "profiles"/i)).to be_empty
      expect(queries.grep(/FROM "users_settings"/i)).to be_empty
    end

    describe "native vs Jbuilder parity and email visibility contract" do
      let(:owner_secret) { create(:api_secret, user: user) }
      let(:owner_headers) { headers.merge("api-key" => owner_secret.secret) }

      it "matches Jbuilder byte-for-byte across caller types and email visibility states", :aggregate_failures do
        user.update!(name: "Ada <Lovelace> & Co.", created_at: Time.utc(2026, 1, 5, 8, 30, 0))
        user.profile.update!(summary: "Line 1\nLine 2 🚀")
        create(:badge_achievement, user: user)
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        caller_headers = { anonymous: headers, other_user: auth_headers, owner: owner_headers }
        use_native = true
        native_results = []
        allow(ForemNative).to receive(:serialize_api_user_json).and_wrap_original do |method, *args, **kwargs|
          next nil unless use_native

          method.call(*args, **kwargs).tap { |res| native_results << res }
        end

        Time.use_zone("UTC") do
          [
            [:anonymous, false, false],
            [:anonymous, true, false],
            [:other_user, false, false],
            [:other_user, true, true],
            [:owner, false, true],
            [:owner, true, true],
          ].each do |caller_kind, display_email, expect_email|
            user.setting.update_column(:display_email_on_profile, display_email)
            req_headers = caller_headers.fetch(caller_kind)
            expected_email = expect_email ? user.email : nil

            use_native = true
            native_results.clear
            get api_user_path(user.id), headers: req_headers
            expect(response).to have_http_status(:ok)
            native_body = response.body
            native_media_type = response.media_type
            expect(native_results.length).to eq(1)
            expect(native_results.first).to be_a(String)
            expect(response.parsed_body["email"]).to eq(expected_email)

            use_native = false
            get api_user_path(user.id), headers: req_headers
            expect(response).to have_http_status(:ok)
            expect(response.media_type).to eq(native_media_type)
            expect(response.parsed_body["email"]).to eq(expected_email)
            expect(native_body).to eq(response.body)
          end
        end
      end
    end
  end

  describe "GET /api/users/me" do
    context "when unauthenticated or unauthorized" do
      it "returns unauthorized for missing, invalid, or malformed api keys", :aggregate_failures do
        get me_api_users_path, headers: headers
        expect(response).to have_http_status(:unauthorized)

        get me_api_users_path, headers: headers.merge({ "api-key" => "invalid api key" })
        expect(response).to have_http_status(:unauthorized)

        invalid_keys = [
          "",
          (+"invalid\xFFkey").force_encoding(Encoding::ASCII_8BIT),
          (+"truncated\xE2\x80").force_encoding(Encoding::ASCII_8BIT),
          (+"\xC3\xA9").force_encoding(Encoding::ASCII_8BIT),
          (+"invalid\xFFkey").force_encoding(Encoding::UTF_8),
          "null\x00key",
          "null\x00key".encode(Encoding::UTF_16LE),
          "null\x00key".encode(Encoding::UTF_16BE),
        ]

        allow(ApiSecret).to receive(:includes).and_call_original

        invalid_keys.each do |invalid_key|
          ActiveRecord::Base.connection.unprepared_statement do
            get me_api_users_path, headers: headers.merge("api-key" => invalid_key)
          end

          expect(response).to have_http_status(:unauthorized)
        end

        expect(ApiSecret).not_to have_received(:includes)
      end
    end

    context "with delegated Bearer authentication" do
      delegated_signing_key = OpenSSL::PKey::RSA.generate(2048)

      let(:signing_key) { delegated_signing_key }
      let(:issuer_user_id) { SecureRandom.uuid }
      let(:delegated_user) { create(:user, profile_image: nil) }
      let(:key_id) { "active-key" }
      let(:jwks_client) { instance_double(DelegatedAccess::JwksClient) }
      let(:verifier) do
        DelegatedAccess::Verifier.new(
          issuer: "https://issuer.example.test",
          audience: "https://community.example.test",
          owner_claim: "https://issuer.example.test/claims/user_id",
          jwks_client: jwks_client,
          maximum_token_lifetime: 60,
          jwks_cache_lifetime: 60,
        )
      end
      let(:delegated_config) do
        ActiveSupport::OrderedOptions.new.tap do |config|
          config.enabled = true
          config.issuer = "https://issuer.example.test"
          config.audience = "https://community.example.test"
          config.identity_provider = Authentication::Providers.available.first.to_s
          config.owner_claim = "https://issuer.example.test/claims/user_id"
          config.jwks_uri = "https://issuer.example.test/.well-known/jwks.json"
          config.verifier = verifier
        end.freeze
      end
      let(:claims) do
        {
          "iss" => delegated_config.issuer,
          "aud" => delegated_config.audience,
          "sub" => issuer_user_id,
          "client_id" => "trusted-client",
          "scope" => "profile:read",
          "iat" => Time.current.to_i,
          "nbf" => Time.current.to_i,
          "exp" => 30.seconds.from_now.to_i,
          "jti" => SecureRandom.uuid,
          delegated_config.owner_claim => delegated_user.id.to_s
        }
      end
      let(:token) { JWT.encode(claims, signing_key, "RS256", { kid: key_id, typ: "at+jwt" }) }
      let(:jwk) do
        JWT::JWK.new(signing_key.public_key, key_id).export.transform_keys(&:to_s).merge(
          "use" => "sig",
          "alg" => "RS256",
        )
      end

      before do
        Identity.create!(user: delegated_user, provider: delegated_config.identity_provider, uid: issuer_user_id)
        allow(Rails.application.config.x).to receive(:delegated_access).and_return(delegated_config)
        allow(jwks_client).to receive(:fetch).and_return({ "keys" => [jwk] }.to_json)
      end

      it "handles valid tokens across scopes, JWKS outages, malformed headers, owner mismatches, and inactive users",
         :aggregate_failures do
        allow(jwks_client).to receive(:fetch).and_raise(DelegatedAccess::JwksClient::Error)
        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")
        expect(response).to have_http_status(:service_unavailable)
        expect(response.parsed_body).to eq("error" => "delegated access unavailable", "status" => 503)

        allow(jwks_client).to receive(:fetch).and_return({ "keys" => [jwk] }.to_json)

        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["id"]).to eq(delegated_user.id)

        other_scope_token = JWT.encode(claims.merge("scope" => "articles:read"), signing_key, "RS256",
                                       { kid: key_id, typ: "at+jwt" })
        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{other_scope_token}")
        expect(response).to have_http_status(:ok)

        mismatched_token = JWT.encode(
          claims.merge(delegated_config.owner_claim => api_secret_user.id.to_s),
          signing_key, "RS256", { kid: key_id, typ: "at+jwt" }
        )
        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{mismatched_token}")
        expect(response).to have_http_status(:unauthorized)

        get me_api_users_path, headers: auth_headers.merge("Authorization" => "Basic ignored, Bearer invalid")
        expect(response).to have_http_status(:unauthorized)

        delegated_user.update!(registered: false)
        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")
        expect(response).to have_http_status(:unauthorized)

        delegated_user.update!(registered: true)
        delegated_user.add_role(:suspended)
        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "with a Bearer header while delegated access is disabled" do
      before do
        disabled = ActiveSupport::OrderedOptions.new.tap { |config| config.enabled = false }.freeze
        allow(Rails.application.config.x).to receive(:delegated_access).and_return(disabled)
      end

      it "ignores Bearer headers when an api-key is present and rejects Bearer-only requests", :aggregate_failures do
        get me_api_users_path, headers: auth_headers.merge("Authorization" => "Bearer some.jwt.token")
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["id"]).to eq(api_secret_user.id)

        get me_api_users_path, headers: auth_headers.merge("Authorization" => "Basic ignored, Bearer invalid")
        expect(response).to have_http_status(:ok)

        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer some.jwt.token")
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      let(:user) { api_secret_user }

      it "returns the user payload with email, badges, non-spam followers, private access, and native parity",
         :aggregate_failures do
        user.update!(name: "Ada <Me> & Co.", created_at: Time.utc(2026, 1, 5, 8, 30, 0))
        user.setting.update_column(:display_email_on_profile, false)
        create(:badge_achievement, user: user)
        create(:follow, followable: user, follower: super_admin_user)
        spam_follower = create(:user, :spam, :without_profile, profile_image: nil)
        create(:follow, followable: user, follower: spam_follower)

        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          native_results = []
          allow(ForemNative).to receive(:serialize_api_user_json).and_wrap_original do |method, *args, **kwargs|
            method.call(*args, **kwargs).tap { |res| native_results << res }
          end

          get me_api_users_path, headers: auth_headers

          expect(response).to have_http_status(:ok)
          native_body = response.body
          expect(native_results.length).to eq(1)
          expect(native_results.first).to be_a(String)

          response_user = response.parsed_body
          expect(response_user["type_of"]).to eq("user")
          %w[id username name twitter_username github_username].each do |attr|
            expect(response_user[attr]).to eq(user.public_send(attr))
          end
          %w[summary website_url location].each do |attr|
            expect(response_user[attr]).to eq(user.profile.public_send(attr))
          end
          expect(response_user["joined_at"]).to eq(user.created_at.strftime("%b %e, %Y"))
          expect(response_user["profile_image"]).to eq(user.profile_image_url_for(length: 320))
          expect(response_user["badge_ids"]).to eq(user.badge_ids)
          expect(response_user["email"]).to eq(user.email)
          expect(response_user["followers_count"]).to eq(1)

          allow(ForemNative).to receive(:serialize_api_user_json).and_return(nil)
          get me_api_users_path, headers: auth_headers
          expect(native_body).to eq(response.body)
        end

        allow(Settings::UserExperience).to receive(:public).and_return(false)
        get me_api_users_path, headers: auth_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["id"]).to eq(user.id)
      end
    end
  end

  describe "GET /api/users/search", :aggregate_failures do
    let(:user) { api_secret_user }

    context "when unauthenticated or unauthorized" do
      it "returns unauthorized for missing, invalid, or non-admin api keys" do
        get api_users_search_path(email: "target@example.com"), headers: headers
        expect(response).to have_http_status(:unauthorized)

        get api_users_search_path(email: "target@example.com"),
            headers: headers.merge({ "api-key" => "invalid api key" })
        expect(response).to have_http_status(:unauthorized)

        get api_users_search_path(email: "target@example.com"), headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      let(:auth_headers) { headers.merge({ "api-key" => super_admin_secret.secret }) }

      it "finds a user by email without extra queries, returns 404 when missing, and matches Jbuilder natively" do
        get api_users_search_path, headers: auth_headers
        expect(response).to have_http_status(:not_found)

        get api_users_search_path(email: "missing@example.com"), headers: auth_headers
        expect(response).to have_http_status(:not_found)

        user # create the lazy user (and its profile/setting) before capturing request SQL
        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get api_users_search_path(email: user.email), headers: auth_headers
        end

        expect(response).to have_http_status(:ok)
        response_user = response.parsed_body
        expect(response_user["type_of"]).to eq("user")
        %w[id username name twitter_username github_username].each do |attr|
          expect(response_user[attr]).to eq(user.public_send(attr))
        end
        %w[summary website_url location].each do |attr|
          expect(response_user[attr]).to eq(user.profile.public_send(attr))
        end
        expect(queries.grep(/FROM "profiles"/i)).to be_empty
        expect(queries.grep(/FROM "users_settings"/i)).to be_empty

        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        [false, true].each do |display_email|
          user.setting.update_column(:display_email_on_profile, display_email)

          Time.use_zone("UTC") do
            native_results = []
            allow(ForemNative).to receive(:serialize_api_user_json).and_wrap_original do |method, *args, **kwargs|
              method.call(*args, **kwargs).tap { |res| native_results << res }
            end

            get api_users_search_path(email: user.email), headers: auth_headers
            native_body = response.body
            expect(native_results.length).to eq(1)
            expect(native_results.first).to be_a(String)
            expect(response.parsed_body["email"]).to eq(display_email ? user.email : nil)

            allow(ForemNative).to receive(:serialize_api_user_json).and_return(nil)
            get api_users_search_path(email: user.email), headers: auth_headers
            expect(native_body).to eq(response.body)
          end
        end
      end
    end
  end

  describe "PUT /api/users/:id/unpublish", :aggregate_failures do
    let_it_be(:target_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    # Multi-record unpublish and notification cleanup live in spec/services/moderator/unpublish_all_articles_spec.rb.
    let(:target_articles) do
      [create(:article, user: target_user, published: true, with_tags: false, with_main_image: false)]
    end
    let(:target_comments) { [create(:comment, user: target_user, commentable: target_articles.first)] }

    before { Audit::Subscribe.listen listener }

    after { Audit::Subscribe.forget listener }

    context "when unauthenticated or unauthorized" do
      it "returns unauthorized for missing, invalid, or non-admin api keys" do
        put api_user_unpublish_path(id: 0), headers: headers
        expect(response).to have_http_status(:unauthorized)

        put api_user_unpublish_path(id: 0), headers: headers.merge({ "api-key" => "invalid api key" })
        expect(response).to have_http_status(:unauthorized)

        put api_user_unpublish_path(id: 0), headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      let(:auth_headers) { headers.merge({ "api-key" => super_admin_secret.secret }) }

      it "unpublishes articles and comments and records an audit log excluding prior inactive records" do
        expect(target_articles.map(&:published?)).to eq([true])
        expect(target_comments.map(&:deleted)).to eq([false])

        # Pre-existing unpublished/deleted resources must not be included in the AuditLog trail.
        create(:article, user: target_user, published: false, with_tags: false, with_main_image: false)
        create(:comment, user: target_user, commentable: target_articles.first, deleted: true)

        sidekiq_perform_enqueued_jobs(only: Moderator::UnpublishAllArticlesWorker) do
          put api_user_unpublish_path(id: target_user.id), headers: auth_headers
        end

        expect(response).to have_http_status(:no_content)
        expect(target_articles.map { |a| a.reload.published? }).to eq([false])
        expect(target_comments.map { |c| c.reload.deleted }).to eq([true])

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
        expect(log.data["action"]).to eq("api_user_unpublish")
        expect(log.user_id).to eq(super_admin_user.id)
        expect(log.data["target_article_ids"]).to match_array(target_articles.map(&:id))
        expect(log.data["target_comment_ids"]).to match_array(target_comments.map(&:id))
      end

      it "creates a note with custom text or the default text" do
        expect do
          put api_user_unpublish_path(id: target_user.id, note: "hehe"), headers: auth_headers
        end.to change(Note, :count).by(1)
        custom_note = target_user.notes.last
        expect(custom_note.content).to eq("hehe")
        expect(custom_note.reason).to eq("unpublish_all_articles")

        expect do
          put api_user_unpublish_path(id: target_user.id), headers: auth_headers
        end.to change(Note, :count).by(1)
        default_note = target_user.notes.last
        expect(default_note.content).to eq("#{super_admin_user.username} requested unpublish all articles via API")
        expect(default_note.reason).to eq("unpublish_all_articles")
      end
    end
  end
end
