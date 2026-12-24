require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::UserRoles" do
  let_it_be(:regular_user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:regular_api_secret) { create(:api_secret, user: regular_user) }
  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:super_admin_api_secret) { create(:api_secret, user: super_admin) }
  let_it_be(:restricted_mod_user, refind: true) do
    create(:user, :without_profile, :single_resource_admin, resource: UserModeration, profile_image: nil).tap do |user|
      SubPermissions.update_grant(user: user, resource_type: "UserModeration",
                                  sub_permissions: SubPermissions.build(allow: ["mark_spam"]))
    end
  end
  let_it_be(:restricted_mod_api_secret) { create(:api_secret, user: restricted_mod_user) }
  let_it_be(:shared_target, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:second_target, refind: true) { create(:user, :without_profile, profile_image: nil) }

  let(:actor) { super_admin }
  let(:api_secret) { super_admin_api_secret }
  let(:target_user) { shared_target }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:auth_headers) { headers.merge({ "api-key" => api_secret.secret }) }
  let(:listener) { :admin_api }

  def expect_admin_api_audit_log(action)
    log = AuditLog.last
    expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
    expect(log.data["action"]).to eq(action)
    expect(log.data["target_user_id"]).to eq(target_user.id)
    expect(log.user_id).to eq(actor.id)
  end

  describe "authorization" do
    let(:actor) { regular_user }
    let(:api_secret) { regular_api_secret }

    it "rejects missing, invalid, and non-admin API keys across all role endpoints without changing roles",
       :aggregate_failures do
      [[:put, "suspended"], [:put, "spam"], [:delete, "limited"]].each do |verb, role|
        path = verb == :put ? api_user_add_role_path(target_user, role) : api_user_remove_role_path(target_user, role)
        [headers, headers.merge("api-key" => "invalid api key")].each do |request_headers|
          public_send(verb, path, headers: request_headers)
          expect(response).to have_http_status(:unauthorized)
        end
      end

      endpoints = [
        [:put, "suspended"], [:put, "limited"], [:delete, "limited"],
        [:put, "spam"], [:delete, "spam"], [:put, "trusted"],
        [:delete, "trusted"], [:put, "base_subscriber"], [:delete, "base_subscriber"]
      ]

      endpoints.each do |verb, role|
        target_user.roles.clear
        target_user.add_role(role) if verb == :delete
        roles_before = target_user.roles.pluck(:name)
        path = verb == :put ? api_user_add_role_path(target_user, role) : api_user_remove_role_path(target_user, role)

        public_send(verb, path, headers: auth_headers)
        expect(response).to have_http_status(:unauthorized)
        expect(target_user.reload.roles.pluck(:name)).to match_array(roles_before)
      end
    end
  end

  describe "PUT /api/users/:id/suspend", :aggregate_failures do
    let(:payload) { { note: "Violated CoC despite multiple warnings" } }

    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      it "suspends a user, creates a note, and logs an audit entry", :aggregate_failures do
        expect do
          put api_user_add_role_path(id: target_user.id, role: "suspended"),
              params: payload,
              headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.suspended?).to be true
          expect(Note.last.content).to eq(payload[:note])
          expect_admin_api_audit_log("api_user_suspend")
        end.to change(Note, :count).by(1)
      end
    end
  end

  describe "PUT & DELETE /api/users/:id/limited", :aggregate_failures do
    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      it "adds and removes the limited role, creating notes and audit logs", :aggregate_failures do
        expect do
          put api_user_add_role_path(target_user, "limited"), headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.limited?).to be true
          expect(Note.last.content).to match(/username\d+ updated username\d+/)
          expect_admin_api_audit_log("api_user_limited")
        end.to change(Note, :count).by(1)

        expect do
          delete api_user_remove_role_path(target_user, "limited"), headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.limited?).to be false
          expect(target_user.roles).to eq([])
          expect(Note.last.content).to match(/username\d+ updated username\d+/)
          expect_admin_api_audit_log("api_user_remove_limited")
        end.to change(Note, :count).by(1)
      end
    end
  end

  describe "PUT & DELETE /api/users/:id/spam", :aggregate_failures do
    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      it "adds and removes the spam role, creating notes and audit logs", :aggregate_failures do
        expect do
          put api_user_add_role_path(target_user, "spam"), headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.spam?).to be true
          expect(Note.last.content).to match(/username\d+ updated username\d+/)
          expect_admin_api_audit_log("api_user_spam")
        end.to change(Note, :count).by(1)

        expect do
          delete api_user_remove_role_path(target_user, "spam"), headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.spam?).to be false
          expect(target_user.roles).to eq([])
          expect(Note.last.content).to match(/username\d+ updated username\d+/)
          expect_admin_api_audit_log("api_user_remove_spam")
        end.to change(Note, :count).by(1)
      end
    end
  end

  describe "PUT & DELETE /api/users/:id/trusted", :aggregate_failures do
    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      it "adds and removes the trusted role, creating notes and audit logs", :aggregate_failures do
        expect do
          put api_user_add_role_path(target_user, "trusted"), headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.has_trusted_role?).to be true
          expect(Note.last.content).to match(/username\d+ updated username\d+/)
          expect_admin_api_audit_log("api_user_trusted")
        end.to change(Note, :count).by(1)

        expect do
          delete api_user_remove_role_path(target_user, "trusted"), headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.has_trusted_role?).to be false
          expect(target_user.roles).to eq([])
          expect(Note.last.content).to match(/username\d+ updated username\d+/)
          expect_admin_api_audit_log("api_user_remove_trusted")
        end.to change(Note, :count).by(1)
      end
    end
  end

  describe "PUT /api/users/:id/base_subscriber", :aggregate_failures do
    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      it "assigns base_subscriber, sends email, logs an audit entry, and is idempotent", :aggregate_failures do
        allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)

        expect do
          put api_user_add_role_path(target_user, "base_subscriber"), headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.base_subscriber?).to be true
          expect(Note.last.reason).to eq("Base Subscriber")
          expect(ActionMailer::Base.deliveries.last.to).to eq([target_user.email])
          expect_admin_api_audit_log("api_user_base_subscriber")
        end.to change(Note, :count).by(1)
          .and change { ActionMailer::Base.deliveries.count }.by(1)
          .and change(AuditLog, :count).by(1)

        expect do
          put api_user_add_role_path(target_user, "base_subscriber"), headers: auth_headers

          expect(response).to have_http_status(:no_content)
          expect(target_user.reload.base_subscriber?).to be true
        end.to not_change { ActionMailer::Base.deliveries.count }
          .and not_change(Note, :count)
          .and not_change(AuditLog, :count)
      end
    end
  end

  describe "DELETE /api/users/:id/base_subscriber", :aggregate_failures do
    let(:target_user) do
      shared_target.add_role(:trusted)
      shared_target.add_role(:base_subscriber)
      shared_target
    end

    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      it "removes only the base_subscriber role, touches user and profile, logs an audit entry, and is idempotent" do
        target_user.update_columns(updated_at: 1.day.ago)
        target_user.profile.update_columns(updated_at: 1.day.ago)

        delete api_user_remove_role_path(target_user, "base_subscriber"), headers: auth_headers

        expect(response).to have_http_status(:no_content)
        target_user.reload
        expect(target_user.base_subscriber?).to be false
        expect(target_user.has_trusted_role?).to be true
        expect(target_user.updated_at).to be > 1.hour.ago
        expect(target_user.profile.reload.updated_at).to be > 1.hour.ago
        expect_admin_api_audit_log("api_user_remove_base_subscriber")

        delete api_user_remove_role_path(target_user, "base_subscriber"), headers: auth_headers

        expect(response).to have_http_status(:no_content)
        expect(target_user.reload.base_subscriber?).to be false
      end
    end
  end

  describe "DELETE /api/users/:id/limited for a base subscriber" do
    let(:target_user) do
      shared_target.add_role(:limited)
      shared_target.add_role(:base_subscriber)
      shared_target
    end

    it "keeps the base_subscriber role" do
      delete api_user_remove_role_path(target_user, "limited"), headers: auth_headers

      expect(response).to have_http_status(:no_content)
      expect(target_user.reload.limited?).to be false
      expect(target_user.base_subscriber?).to be true
    end
  end

  describe "UserModeration mark_spam sub-permission" do
    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "with 6-tier caller matrix for PUT /api/users/:id/spam" do
      let(:second_target_user) { second_target }
      let(:super_admin_target_user) { second_target }
      let(:matrix_resource_class) { UserModeration }
      let(:matrix_clause) { "mark_spam" }
      let(:matrix_headers) { headers }
      let(:matrix_success_status) { :no_content }
      let(:matrix_replay_status) { :no_content }
      let(:matrix_replay_compare_body) { false }
      let(:matrix_audit_slug) { "api_user_spam" }
      let(:matrix_rate_limit_setting) { :api_user_spam_marking }
      let(:matrix_valid_payload) { { id: target_user.id } }
      let(:matrix_second_valid_payload) { { id: second_target_user.id } }
      let(:matrix_tier6_super_admin_payload) { { id: super_admin_target_user.id } }
      let(:perform_matrix_request) do
        lambda do |payload:, headers:|
          put api_user_add_role_path(payload[:id], "spam"), headers: headers
        end
      end

      it_behaves_like "a 6-tier sub-permission caller matrix"
    end

    context "when caller has restricted UserModeration mark_spam grant" do
      let(:actor) { restricted_mod_user }
      let(:api_secret) { restricted_mod_api_secret }

      it "records a custom note from the JSON body and cache-control no-store when marking an ordinary user as spam",
         :aggregate_failures do
        put api_user_add_role_path(target_user, "spam"),
            params: { note: "Exam-dump comment spam" }.to_json,
            headers: auth_headers.merge("Content-Type" => "application/json")

        expect(response).to have_http_status(:no_content)
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(target_user.reload.spam?).to be true
        expect(Note.last.reason).to eq(Users::MarkAsSpam::DELEGATED_NOTE_REASON)
        expect(Note.last.content).to eq("Exam-dump comment spam")
        expect_admin_api_audit_log("api_user_spam")
      end

      it "persists the JSON body note verbatim on a Bearer-only delegated request", :aggregate_failures do
        signing_key = DelegatedAccessTestKeys.primary_key
        key_id = "user-roles-key"
        issuer_user_id = "issuer-bot-123"
        jwks_client = instance_double(DelegatedAccess::JwksClient)
        verifier = DelegatedAccess::Verifier.new(
          issuer: "https://issuer.example.test",
          audience: "https://community.example.test",
          owner_claim: "https://issuer.example.test/claims/user_id",
          jwks_client: jwks_client,
          maximum_token_lifetime: 60,
          jwks_cache_lifetime: 60,
        )
        delegated_config = ActiveSupport::OrderedOptions.new.tap do |config|
          config.enabled = true
          config.issuer = "https://issuer.example.test"
          config.audience = "https://community.example.test"
          config.identity_provider = Authentication::Providers.available.first.to_s
          config.owner_claim = "https://issuer.example.test/claims/user_id"
          config.jwks_uri = "https://issuer.example.test/.well-known/jwks.json"
          config.verifier = verifier
        end.freeze
        jwk = JWT::JWK.new(signing_key.public_key, key_id).export.transform_keys(&:to_s).merge(
          "use" => "sig",
          "alg" => "RS256",
        )
        token = JWT.encode(
          {
            "iss" => delegated_config.issuer,
            "aud" => delegated_config.audience,
            "sub" => issuer_user_id,
            "client_id" => "trusted-client",
            "scope" => "moderation:write",
            "iat" => Time.current.to_i,
            "nbf" => Time.current.to_i,
            "exp" => 30.seconds.from_now.to_i,
            "jti" => SecureRandom.uuid,
            delegated_config.owner_claim => restricted_mod_user.id.to_s
          },
          signing_key,
          "RS256",
          { kid: key_id, typ: "at+jwt" },
        )
        Identity.create!(user: restricted_mod_user, provider: delegated_config.identity_provider, uid: issuer_user_id)
        allow(Rails.application.config.x).to receive(:delegated_access).and_return(delegated_config)
        allow(jwks_client).to receive(:fetch).and_return({ "keys" => [jwk] }.to_json)

        bearer_headers = headers.merge(
          "Authorization" => "Bearer #{token}",
          "Content-Type" => "application/json",
        )
        put api_user_add_role_path(target_user, "spam"),
            params: { note: "Bearer body moderation note" }.to_json,
            headers: bearer_headers

        expect(response).to have_http_status(:no_content)
        expect(target_user.reload.spam?).to be true
        expect(Note.last.content).to eq("Bearer body moderation note")
      end

      it "refuses protected targets with 422 without changing roles or writing audit logs", :aggregate_failures do
        shared_target.add_role(:admin)
        second_target.add_role(:trusted)

        [restricted_mod_user, shared_target, second_target].each do |protected_target|
          expect do
            put api_user_add_role_path(protected_target, "spam"), headers: auth_headers
            expect(response).to have_http_status(:unprocessable_entity)
            expect(response.parsed_body).to eq(
              "error" => Users::MarkAsSpam::RESTRICTED_ERROR,
              "status" => 422,
            )
            expect(protected_target.reload.spam?).to be false
          end.to not_change(AuditLog, :count).and not_change(Note, :count)
        end
      end

      it "blocks DELETE /api/users/:id/spam and all other user role endpoints", :aggregate_failures do
        target_user.add_role(:spam)
        delete api_user_remove_role_path(target_user, "spam"), headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
        expect(target_user.reload.spam?).to be true

        %w[suspended limited trusted base_subscriber].each do |role|
          put api_user_add_role_path(target_user, role), headers: auth_headers
          expect(response).to have_http_status(:unauthorized)
        end
      end

      it "does not grant access to admin member management" do
        sign_in restricted_mod_user
        expect { get admin_users_path }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    it "returns 401 before looking up nonexistent user IDs for unauthorized callers" do
      put api_user_add_role_path(999_999_999, "spam"), headers: headers.merge("api-key" => regular_api_secret.secret)
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
