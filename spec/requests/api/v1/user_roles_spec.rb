require "rails_helper"

RSpec.describe "Api::V1::UserRoles" do
  let(:api_secret) { create(:api_secret, user: create(:user)) }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:auth_headers) { headers.merge({ "api-key" => api_secret.secret }) }
  let(:listener) { :admin_api }

  # Omit profile images (and profiles unless requested) to avoid unnecessary factory overhead.
  def create(name, *traits, **options)
    return super unless name == :user

    traits = [:without_profile, *traits] unless options.delete(:with_profile)
    super(:user, *traits, profile_image: nil, **options)
  end

  def expect_admin_api_audit_log(action)
    log = AuditLog.last
    expect(log.category).to eq(AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)
    expect(log.data["action"]).to eq(action)
    expect(log.data["target_user_id"]).to eq(target_user.id)
    expect(log.user_id).to eq(api_secret.user.id)
  end

  describe "authorization" do
    let(:target_user) { create(:user) }

    it "rejects missing, invalid, and non-admin API keys across all role endpoints without changing roles",
       :aggregate_failures do
      endpoints = [
        [:put, "suspended"], [:put, "limited"], [:delete, "limited"],
        [:put, "spam"], [:delete, "spam"], [:put, "trusted"],
        [:delete, "trusted"], [:put, "base_subscriber"], [:delete, "base_subscriber"]
      ]
      unauthorized_headers = [headers, headers.merge("api-key" => "invalid api key"), auth_headers]

      endpoints.each do |verb, role|
        target_user.roles.clear
        target_user.add_role(role) if verb == :delete
        roles_before = target_user.roles.pluck(:name)
        path = verb == :put ? api_user_add_role_path(target_user, role) : api_user_remove_role_path(target_user, role)

        unauthorized_headers.each do |request_headers|
          public_send(verb, path, headers: request_headers)
          expect(response).to have_http_status(:unauthorized)
        end

        expect(target_user.reload.roles.pluck(:name)).to match_array(roles_before)
      end
    end
  end

  describe "PUT /api/users/:id/suspend", :aggregate_failures do
    let(:target_user) { create(:user) }
    let(:payload) { { note: "Violated CoC despite multiple warnings" } }

    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      before { api_secret.user.add_role(:super_admin) }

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
    let(:target_user) { create(:user) }

    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      before { api_secret.user.add_role(:super_admin) }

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
    let(:target_user) { create(:user, with_profile: true) }

    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      before { api_secret.user.add_role(:super_admin) }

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
    let(:target_user) { create(:user) }

    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      before { api_secret.user.add_role(:super_admin) }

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
    let(:target_user) { create(:user) }

    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      before { api_secret.user.add_role(:super_admin) }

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
      user = create(:user, :trusted, with_profile: true)
      user.add_role(:base_subscriber)
      user
    end

    before { Audit::Subscribe.listen listener }
    after { Audit::Subscribe.forget listener }

    context "when request is authenticated" do
      before { api_secret.user.add_role(:super_admin) }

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
      user = create(:user, :limited)
      user.add_role(:base_subscriber)
      user
    end

    before { api_secret.user.add_role(:super_admin) }

    it "keeps the base_subscriber role" do
      delete api_user_remove_role_path(target_user, "limited"), headers: auth_headers

      expect(response).to have_http_status(:no_content)
      expect(target_user.reload.limited?).to be false
      expect(target_user.base_subscriber?).to be true
    end
  end
end
