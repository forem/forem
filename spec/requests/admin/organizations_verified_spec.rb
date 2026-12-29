require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/content_manager/organizations verified" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization, verified: false) }

  before do
    sign_in(admin)
  end

  describe "PATCH /admin/organizations/:id/update_verified" do
    it "enables verified status and sets baseline_score" do
      expect do
        patch update_verified_admin_organization_path(organization),
              params: { verified: "true" }
      end.to change { organization.reload.verified }.from(false).to(true)

      expect(organization.verified_at).to be_present
      expect(organization.verification_status).to eq(Organization::VERIFICATION_STATUS_ADMIN)
      expect(organization.baseline_score).to eq(Settings::UserExperience.index_minimum_score.to_i)
      expect(response).to redirect_to(admin_organization_path(organization))
      expect(flash[:notice]).to include("verified")
    end

    it "disables verified status and resets baseline_score to 0" do
      organization.update(verified: true, verified_at: Time.current)
      expect(organization.reload.baseline_score).to eq(Settings::UserExperience.index_minimum_score.to_i)

      expect do
        patch update_verified_admin_organization_path(organization),
              params: { verified: "false" }
      end.to change { organization.reload.verified }.from(true).to(false)

      expect(organization.verified_at).to be_nil
      expect(organization.verification_url).to be_nil
      expect(organization.baseline_score).to eq(0)
      expect(response).to redirect_to(admin_organization_path(organization))
    end

    it "creates a note when verifying" do
      expect do
        patch update_verified_admin_organization_path(organization),
              params: { verified: "true" }
      end.to change(Note, :count).by(1)

      note = Note.last
      expect(note.noteable).to eq(organization)
      expect(note.author).to eq(admin)
      expect(note.content).to include("enabled")
    end

    it "creates a note when revoking verification" do
      organization.update(verified: true, verified_at: Time.current)

      expect do
        patch update_verified_admin_organization_path(organization),
              params: { verified: "false" }
      end.to change(Note, :count).by(1)

      note = Note.last
      expect(note.content).to include("disabled")
    end

    context "with audit logging" do
      before { Audit::Subscribe.listen :moderator }

      after { Audit::Subscribe.forget :moderator }

      it "creates an audit log record" do
        expect do
          patch update_verified_admin_organization_path(organization),
                params: { verified: "true" }
        end.to change(AuditLog, :count).by(1)

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::MODERATOR_AUDIT_LOG_CATEGORY)
        expect(log.user_id).to eq(admin.id)
        expect(log.data["action"]).to eq("update_verified")
        expect(log.data["target_organization_id"]).to eq(organization.id)
      end
    end
  end
end
