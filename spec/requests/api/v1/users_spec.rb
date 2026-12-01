require "rails_helper"

RSpec.describe "Api::V1::Users" do
  let(:api_secret) { create(:api_secret) }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:auth_headers) { headers.merge({ "api-key" => api_secret.secret }) }
  let(:listener) { :admin_api }

  describe "GET /api/users/:id" do
    let!(:user) do
      create(:user,
             profile_image: "",
             _skip_creating_profile: true,
             profile: create(:profile, summary: "Something something"))
    end

    it "returns 404 if the user id is not found" do
      get api_user_path("invalid-id"), headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 if the user username is not found" do
      get api_user_path("by_username"), params: { url: "invalid-username" }, headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 if the user is not registered" do
      user.update_column(:registered, false)
      get api_user_path(user.id), headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "returns 200 if the user username is found" do
      get api_user_path("by_username"), params: { url: user.username }, headers: headers
      expect(response).to have_http_status(:ok)
    end

    it "returns unauthenticated if no authentication and the Forem instance is set to private" do
      allow(Settings::UserExperience).to receive(:public).and_return(false)
      get api_user_path("by_username"), params: { url: user.username }, headers: headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "returns the correct json representation of the user", :aggregate_failures do
      get api_user_path(user.id), headers: headers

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
      expect(response_user.key?("followers_count")).to be false
    end

    it "doesn't include email for unauthenticated requests even if display_email_on_profile is true" do
      user.setting.update_column(:display_email_on_profile, true)
      get api_user_path("by_username"), params: { url: user.username }, headers: headers
      response_user = response.parsed_body
      expect(response_user).to have_key("email")
      expect(response_user["email"]).to be_nil
    end

    it "includes email for authenticated requests if display_email_on_profile is set to true" do
      user.setting.update_column(:display_email_on_profile, true)
      get api_user_path("by_username"), params: { url: user.username }, headers: auth_headers
      response_user = response.parsed_body
      expect(response_user["email"]).to eq(user.email)
    end

    it "doesn't include email if display_email_on_profile is false" do
      get api_user_path("by_username"), params: { url: user.username }, headers: auth_headers
      response_user = response.parsed_body
      expect(response_user.key?("email")).to be true
      expect(response_user["email"]).to be_nil
    end

    it "includes badge_ids" do
      achievement = create(:badge_achievement, user: user)
      badge_ids = [achievement.badge_id]
      get api_user_path("by_username"), params: { url: user.username }, headers: headers
      response_user = response.parsed_body
      expect(response_user["badge_ids"]).to eq(badge_ids)
    end

    it "hydrates joined profile and setting attributes without extra queries" do
      user.setting.update_column(:display_email_on_profile, true)
      api_secret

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

      before do
        user.update!(name: "Ada <Lovelace> & Co.", created_at: Time.utc(2026, 1, 5, 8, 30, 0))
        user.profile.update!(summary: "Line 1\nLine 2 🚀")
        create(:badge_achievement, user: user)
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")
      end

      [
        [:anonymous, false, false],
        [:anonymous, true, false],
        [:other_user, false, false],
        [:other_user, true, true],
        [:owner, false, true],
        [:owner, true, true],
      ].each do |caller_kind, display_email, expect_email|
        it "matches Jbuilder byte-for-byte for #{caller_kind} when display_email_on_profile=#{display_email}",
           :aggregate_failures do
          user.setting.update_column(:display_email_on_profile, display_email)
          req_headers = case caller_kind
                        when :anonymous then headers
                        when :other_user then auth_headers
                        when :owner then owner_headers
                        end

          Time.use_zone("UTC") do
            native_results = []
            allow(ForemNative).to receive(:serialize_api_user_json).and_wrap_original do |method, *args, **kwargs|
              method.call(*args, **kwargs).tap { |res| native_results << res }
            end

            get api_user_path(user.id), headers: req_headers
            expect(response).to have_http_status(:ok)
            native_body = response.body
            native_media_type = response.media_type
            expected_email = expect_email ? user.email : nil
            expect(native_results.length).to eq(1)
            expect(native_results.first).to be_a(String)
            expect(response.parsed_body["email"]).to eq(expected_email)

            allow(ForemNative).to receive(:serialize_api_user_json).and_return(nil)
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
    context "when unauthenticated" do
      it "returns unauthorized" do
        get me_api_users_path, headers: headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when unauthorized" do
      it "returns unauthorized" do
        get me_api_users_path, headers: headers.merge({ "api-key" => "invalid api key" })
        expect(response).to have_http_status(:unauthorized)
      end

      it "returns unauthorized when the api-key header has invalid multibyte characters or null bytes",
         :aggregate_failures do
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
      let(:signing_key) { OpenSSL::PKey::RSA.generate(2048) }
      let(:issuer_user_id) { SecureRandom.uuid }
      let(:delegated_user) { create(:user) }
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

      it "returns the delegated user" do
        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["id"]).to eq(delegated_user.id)
      end

      it "leaves scope authorization to the trusted delegation service" do
        claims["scope"] = "articles:read"

        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")

        expect(response).to have_http_status(:ok)
      end

      it "rejects a token whose owner claim does not match the linked Forem user" do
        claims[delegated_config.owner_claim] = create(:user).id.to_s

        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")

        expect(response).to have_http_status(:unauthorized)
      end

      it "rejects a suspended mapped user" do
        delegated_user.add_role(:suspended)

        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")

        expect(response).to have_http_status(:unauthorized)
      end

      it "rejects an unregistered mapped user" do
        delegated_user.update!(registered: false)

        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")

        expect(response).to have_http_status(:unauthorized)
      end

      it "returns service unavailable when no usable key set can be retrieved" do
        allow(jwks_client).to receive(:fetch).and_raise(DelegatedAccess::JwksClient::Error)

        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer #{token}")

        expect(response).to have_http_status(:service_unavailable)
        expect(response.parsed_body).to eq("error" => "delegated access unavailable", "status" => 503)
      end

      it "does not fall back to a valid API key when Bearer appears in a malformed header" do
        get me_api_users_path, headers: auth_headers.merge("Authorization" => "Basic ignored, Bearer invalid")

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "with a Bearer header while delegated access is disabled" do
      before do
        disabled = ActiveSupport::OrderedOptions.new.tap { |config| config.enabled = false }.freeze
        allow(Rails.application.config.x).to receive(:delegated_access).and_return(disabled)
      end

      it "ignores the Bearer header and authenticates with the api-key as before" do
        get me_api_users_path, headers: auth_headers.merge("Authorization" => "Bearer some.jwt.token")

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["id"]).to eq(api_secret.user.id)
      end

      it "ignores a malformed Bearer header too" do
        get me_api_users_path, headers: auth_headers.merge("Authorization" => "Basic ignored, Bearer invalid")

        expect(response).to have_http_status(:ok)
      end

      it "does not treat a Bearer token as a credential" do
        get me_api_users_path, headers: headers.merge("Authorization" => "Bearer some.jwt.token")

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      let(:user) { api_secret.user }

      it "returns the correct json representation of the user", :aggregate_failures do
        create(:badge_achievement, user: user)

        get me_api_users_path, headers: auth_headers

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

        expect(response_user["badge_ids"]).to eq(user.badge_ids)
        expect(response_user["followers_count"]).to eq(user.followers_count)
      end

      it "always includes the user's own email regardless of display_email_on_profile setting" do
        user.setting.update_column(:display_email_on_profile, false)

        get me_api_users_path, headers: auth_headers

        expect(response).to have_http_status(:ok)
        response_user = response.parsed_body
        expect(response_user["email"]).to eq(user.email)
      end

      it "returns 200 if no authentication and the Forem instance is set to private but user is authenticated" do
        allow(Settings::UserExperience).to receive(:public).and_return(false)
        get me_api_users_path, headers: auth_headers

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
      end

      it "returns followers_count" do
        create(:follow, followable: user)
        get me_api_users_path, headers: auth_headers
        response_user = response.parsed_body
        expect(response_user["followers_count"]).to eq(1)
      end

      it "doesn't include spammers in followers_count" do
        follower = create(:user, :spam)
        create(:follow, followable: user, follower: follower)
        get me_api_users_path, headers: auth_headers
        response_user = response.parsed_body
        expect(response_user["followers_count"]).to eq(0)
      end

      it "matches Jbuilder byte-for-byte via ForemNative under UTC", :aggregate_failures do
        user.update!(name: "Ada <Me> & Co.", created_at: Time.utc(2026, 1, 5, 8, 30, 0))
        user.setting.update_column(:display_email_on_profile, false)
        create(:badge_achievement, user: user)
        create(:follow, followable: user)
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          native_results = []
          allow(ForemNative).to receive(:serialize_api_user_json).and_wrap_original do |method, *args, **kwargs|
            method.call(*args, **kwargs).tap { |res| native_results << res }
          end

          get me_api_users_path, headers: auth_headers
          native_body = response.body
          expect(native_results.length).to eq(1)
          expect(native_results.first).to be_a(String)
          expect(response.parsed_body["email"]).to eq(user.email)
          expect(response.parsed_body["followers_count"]).to eq(1)

          allow(ForemNative).to receive(:serialize_api_user_json).and_return(nil)
          get me_api_users_path, headers: auth_headers
          expect(native_body).to eq(response.body)
        end
      end
    end
  end

  describe "GET /api/users/search", :aggregate_failures do
    let!(:user) { create(:user) }

    context "when unauthenticated" do
      it "returns unauthorized" do
        get api_users_search_path(email: user.email),
            headers: headers

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when unauthorized" do
      it "returns unauthorized if api key is invalid" do
        get api_users_search_path(email: user.email),
            headers: headers.merge({ "api-key" => "invalid api key" })

        expect(response).to have_http_status(:unauthorized)
      end

      it "returns unauthorized if api key belongs to non-admin user" do
        get api_users_search_path(email: user.email),
            headers: auth_headers

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      before { api_secret.user.add_role(:super_admin) }

      it "returns 200 when finds a user" do
        get api_users_search_path(email: user.email), headers: auth_headers
        expect(response).to have_http_status(:ok)
      end

      it "finds a user without issuing separate profile or setting queries" do
        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get api_users_search_path(email: user.email), headers: auth_headers
        end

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
      end

      it "returns not found when no email is passed" do
        get api_users_search_path, headers: auth_headers
        expect(response).to have_http_status(:not_found)
      end

      it "returns not found when user is not found" do
        get api_users_search_path(email: "hello@hello.edu"), headers: auth_headers
        expect(response).to have_http_status(:not_found)
      end

      it "matches Jbuilder byte-for-byte via ForemNative under UTC for both email visibility states",
         :aggregate_failures do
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
    let(:target_user) { create(:user) }
    let!(:target_articles) { create_list(:article, 3, user: target_user, published: true) }
    let!(:target_comments) { create_list(:comment, 3, user: target_user) }

    before { Audit::Subscribe.listen listener }

    after { Audit::Subscribe.forget listener }

    context "when unauthenticated" do
      it "returns unauthorized" do
        put api_user_unpublish_path(id: target_user.id),
            headers: headers

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when unauthorized" do
      it "returns unauthorized if api key is invalid" do
        put api_user_unpublish_path(id: target_user.id),
            headers: headers.merge({ "api-key" => "invalid api key" })

        expect(response).to have_http_status(:unauthorized)
      end

      it "returns unauthorized if api key belongs to non-admin user" do
        put api_user_unpublish_path(id: target_user.id),
            headers: headers

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      before { api_secret.user.add_role(:super_admin) }

      it "is successful in unpublishing a user's comments and articles", :aggregate_failures do
        # User's articles are published and comments exist
        expect(target_articles.map(&:published?)).to contain_exactly(true, true, true)
        expect(target_comments.map(&:deleted)).to contain_exactly(false, false, false)

        sidekiq_perform_enqueued_jobs(only: Moderator::UnpublishAllArticlesWorker) do
          put api_user_unpublish_path(id: target_user.id), headers: auth_headers
        end

        expect(response).to have_http_status(:no_content)

        # Ensure article's aren't published and comments deleted
        # (with boolean attribute so they can be reverted if needed)
        expect(target_articles.map { |a| a.reload.published? }).to contain_exactly(false, false, false)
        expect(target_comments.map { |c| c.reload.deleted }).to contain_exactly(true, true, true)
      end

      it "creates an audit log of the action taken" do
        # These deleted comments/articles are important so that the AuditLog trail won't
        # include previously deleted resources like these in the log. Otherwise the revert
        # action on these would have unintended consequences, i.e. revert a delete/unpublish
        # that wasn't affected by the action taken in the API endpoint request.
        create(:article, user: target_user, published: false)
        create(:comment, user: target_user, deleted: true)

        sidekiq_perform_enqueued_jobs(only: Moderator::UnpublishAllArticlesWorker) do
          put api_user_unpublish_path(id: target_user.id), headers: auth_headers
        end

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
        expect(log.data["action"]).to eq("api_user_unpublish")
        expect(log.user_id).to eq(api_secret.user.id)

        # These ids match the affected articles/comments and not the ones created above
        expect(log.data["target_article_ids"]).to match_array(target_articles.map(&:id))
        expect(log.data["target_comment_ids"]).to match_array(target_comments.map(&:id))
      end

      it "creates a note when note text is passed" do
        sidekiq_perform_enqueued_jobs(only: Moderator::UnpublishAllArticlesWorker) do
          expect do
            put api_user_unpublish_path(id: target_user.id, note: "hehe"), headers: auth_headers
          end.to change(Note, :count).by(1)
        end
        note = target_user.notes.last
        expect(note.content).to eq("hehe")
        expect(note.reason).to eq("unpublish_all_articles")
      end

      it "creates a note with the default text when note text is not passed" do
        sidekiq_perform_enqueued_jobs(only: Moderator::UnpublishAllArticlesWorker) do
          expect do
            put api_user_unpublish_path(id: target_user.id), headers: auth_headers
          end.to change(Note, :count).by(1)
        end
        note = target_user.notes.last
        expect(note.content).to eq("#{api_secret.user.username} requested unpublish all articles via API")
        expect(note.reason).to eq("unpublish_all_articles")
      end
    end
  end
end
