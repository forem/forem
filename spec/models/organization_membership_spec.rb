require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe OrganizationMembership do
  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  describe "validations" do
    subject { build(:organization_membership, user: user, organization: organization) }

    it { is_expected.to validate_presence_of(:type_of_user) }
    it { is_expected.to validate_uniqueness_of(:user_id).scoped_to(:organization_id) }
    it { is_expected.to validate_inclusion_of(:type_of_user).in_array(OrganizationMembership::USER_TYPES) }
  end

  describe "scopes" do
    let_it_be(:user2) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:user3) { create(:user, :without_profile, profile_image: nil) }

    before_all do
      create(:organization_membership, organization: organization, user: user, type_of_user: "admin")
      create(:organization_membership, organization: organization, user: user2, type_of_user: "member")
      create(:organization_membership, organization: organization, user: user3, type_of_user: "pending")
    end

    describe ".pending" do
      it "returns only pending memberships" do
        expect(organization.organization_memberships.pending.count).to eq(1)
        expect(organization.organization_memberships.pending.first.user).to eq(user3)
      end
    end

    describe ".active" do
      it "returns only non-pending memberships" do
        expect(organization.organization_memberships.active.count).to eq(2)
        expect(organization.organization_memberships.active.pluck(:user_id)).to contain_exactly(user.id, user2.id)
      end
    end
  end

  describe "#pending?" do
    it "returns true for pending memberships" do
      membership = build_stubbed(:organization_membership, user: user, organization: organization,
                                                           type_of_user: "pending")
      expect(membership.pending?).to be true
    end

    it "returns false for non-pending memberships" do
      membership = build_stubbed(:organization_membership, user: user, organization: organization,
                                                           type_of_user: "member")
      expect(membership.pending?).to be false
    end
  end

  describe "#confirm!" do
    let_it_be(:membership, refind: true) do
      create(:organization_membership, user: user, organization: organization, type_of_user: "pending")
    end

    it "changes type_of_user from pending to member" do
      expect(membership.type_of_user).to eq("pending")
      membership.confirm!
      expect(membership.reload.type_of_user).to eq("member")
    end

    it "updates the membership" do
      expect { membership.confirm! }.to change { membership.reload.type_of_user }.from("pending").to("member")
    end

    it "touches the user's organization_info_updated_at so profile caches refresh" do
      membership.user.update_column(:organization_info_updated_at, 1.day.ago)
      previous_timestamp = membership.user.reload.organization_info_updated_at
      membership.confirm!
      expect(membership.user.reload.organization_info_updated_at).to be > previous_timestamp
    end
  end

  describe "invitation_token generation" do
    it "generates an invitation token for pending memberships" do
      membership = build(:organization_membership, user: user, organization: organization,
                                                   type_of_user: "pending", invitation_token: nil)
      membership.save!
      expect(membership.invitation_token).to be_present
    end

    it "does not generate an invitation token for non-pending memberships" do
      membership = build(:organization_membership, user: user, organization: organization,
                                                   type_of_user: "member", invitation_token: nil)
      membership.save!
      expect(membership.invitation_token).to be_nil
    end

    it "preserves existing invitation token if present" do
      existing_token = "existing-token-123"
      membership = build(:organization_membership, user: user, organization: organization,
                                                   type_of_user: "pending", invitation_token: existing_token)
      membership.save!
      expect(membership.invitation_token).to eq(existing_token)
    end
  end

  describe "recompiling organization pages" do
    before do
      allow(Organizations::RecompilePagesWorker).to receive(:perform_async)
      allow(FeatureFlag).to receive(:enabled?).and_call_original
      allow(FeatureFlag).to receive(:enabled?).with(:org_readme, anything).and_return(true)
    end

    it "enqueues recompilation on create" do
      create(:organization_membership, organization: organization, user: user)
      expect(Organizations::RecompilePagesWorker).to have_received(:perform_async).with(organization.id)
    end

    it "enqueues recompilation on update" do
      membership = create(:organization_membership, organization: organization, user: user, type_of_user: "pending")
      membership.update!(type_of_user: "member")
      expect(Organizations::RecompilePagesWorker).to have_received(:perform_async).with(organization.id).twice
    end

    it "enqueues recompilation on destroy" do
      membership = create(:organization_membership, organization: organization, user: user)
      membership.destroy!
      expect(Organizations::RecompilePagesWorker).to have_received(:perform_async).with(organization.id).twice
    end
  end

  describe "invitation notifications" do
    let_it_be(:inviter) { create(:user, :without_profile, profile_image: nil) }
    let(:invitee) { user }

    it "enqueues a notification for the invitee when a pending membership is created" do
      membership = nil
      sidekiq_assert_enqueued_with(job: Notifications::OrganizationInvitationWorker) do
        membership = create(:organization_membership, user: invitee, organization: organization,
                                                      type_of_user: "pending", invited_by: inviter)
      end

      expect(membership).to be_persisted
    end

    it "does not notify when the user is added directly as a member" do
      sidekiq_assert_no_enqueued_jobs(only: Notifications::OrganizationInvitationWorker) do
        create(:organization_membership, user: invitee, organization: organization, type_of_user: "member")
      end
    end

    it "updates the invitee's notification when the invitation is confirmed", :aggregate_failures do
      membership = create(:organization_membership, user: invitee, organization: organization,
                                                    type_of_user: "pending")
      notification = Notifications::OrganizationInvitations::Send.call(membership)

      membership.confirm!

      expect(notification.reload.read).to be(true)
      expect(notification.json_data.dig("organization_invitation", "status")).to eq("accepted")
    end

    it "deletes the notification with the membership" do
      membership = create(:organization_membership, user: invitee, organization: organization,
                                                    type_of_user: "pending")
      Notifications::OrganizationInvitations::Send.call(membership)

      expect { membership.destroy }.to change(Notification, :count).by(-1)
    end
  end
end
