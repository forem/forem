require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Update Organization Baseline Score" do
  before_all { RequestStore.clear! }

  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization, baseline_score: 0) }

  before do
    sign_in(super_admin)
  end

  describe "PATCH /admin/content_manager/organizations/:id/update_baseline_score" do
    it "updates the baseline_score successfully" do
      expect(organization.baseline_score).to eq(0)

      patch update_baseline_score_admin_organization_path(organization), params: { baseline_score: 50 }

      organization.reload
      expect(organization.baseline_score).to eq(50)
      expect(response).to redirect_to(admin_organization_path(organization))
      expect(flash[:notice]).to include("Baseline score updated")
    end

    it "creates an audit note for the change" do
      expect do
        patch update_baseline_score_admin_organization_path(organization), params: { baseline_score: 100 }
      end.to change(Note, :count).by(1)

      note = Note.last
      expect(note.noteable).to eq(organization)
      expect(note.content).to include("Baseline score changed from 0 to 100")
      expect(note.author_id).to eq(super_admin.id)
    end

    it "works when updating from a non-zero value" do
      organization.update(baseline_score: 20)

      patch update_baseline_score_admin_organization_path(organization), params: { baseline_score: 0 }

      organization.reload
      expect(organization.baseline_score).to eq(0)
    end

    it "raises an error for negative values" do
      expect do
        patch update_baseline_score_admin_organization_path(organization), params: { baseline_score: -5 }
      end.to raise_error(ActiveRecord::RecordInvalid)

      organization.reload
      expect(organization.baseline_score).to eq(0)
    end

    context "with audit logging" do
      before { Audit::Subscribe.listen :moderator }

      after { Audit::Subscribe.forget :moderator }

      it "creates an audit log record" do
        expect do
          patch update_baseline_score_admin_organization_path(organization), params: { baseline_score: 75 }
        end.to change(AuditLog, :count).by(1)

        log = AuditLog.last
        expect(log.category).to eq(AuditLog::MODERATOR_AUDIT_LOG_CATEGORY)
        expect(log.data["action"]).to eq("update_baseline_score")
        expect(log.user_id).to eq(super_admin.id)
        expect(log.data["target_organization_id"]).to eq(organization.id)
        expect(log.data["old_baseline_score"]).to eq(0)
        expect(log.data["new_baseline_score"]).to eq(75)
      end
    end
  end
end
