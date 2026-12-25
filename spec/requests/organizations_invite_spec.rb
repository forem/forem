require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Organizations Invite" do
  before_all { RequestStore.clear! }

  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:admin_user, refind: true) do
    create(:user, :without_profile, profile_image: nil).tap do |user|
      create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
    end
  end
  let_it_be(:invited_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  def seed_pending_invitations(count, base_time:, step: 1.minute)
    now = Time.current
    users = Array.new(count) do |i|
      slug = "pending_invite_#{SecureRandom.hex(6)}_#{i}"
      { name: "Pending Invite #{i}", username: slug, email: "#{slug}@example.com",
        registered: true, created_at: now, updated_at: now }
    end
    user_ids = User.insert_all(users, returning: %i[id]).rows.flatten
    OrganizationMembership.insert_all(
      user_ids.each_with_index.map do |user_id, i|
        timestamp = base_time + (i * step)
        { user_id: user_id, organization_id: organization.id, type_of_user: "pending",
          invitation_token: SecureRandom.urlsafe_base64(32), created_at: timestamp, updated_at: timestamp }
      end,
      returning: %i[id],
    ).rows.flatten
  end

  def stub_mailer(mailer_class, method_name)
    mail_double = instance_double(ActionMailer::MessageDelivery, deliver_now: true)
    mailer = Struct.new(method_name).new(mail_double)
    allow(mailer_class).to receive(:with).and_return(mailer)
    mail_double
  end

  describe "POST /organizations/:id/invite" do
    let(:invitations_settings_path) { organization_settings_path(organization.slug, anchor: "section-invitations") }

    def sign_in_org_admin
      sign_in admin_user
    end

    context "when organization is not fully trusted" do
      before { sign_in_org_admin }

      it "creates a pending membership, sends an invitation email, and redirects with success", :aggregate_failures do
        mail_double = stub_mailer(OrganizationInvitationMailer, :invitation_email)

        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.to change(OrganizationMembership, :count).by(1)

        membership = OrganizationMembership.last
        expect(membership.user).to eq(invited_user)
        expect(membership.organization).to eq(organization)
        expect(membership.type_of_user).to eq("pending")
        expect(membership.invitation_token).to be_present
        expect(OrganizationInvitationMailer).to have_received(:with).with(membership_id: membership.id)
        expect(mail_double).to have_received(:deliver_now)
        expect(response).to redirect_to(invitations_settings_path)
        expect(flash[:settings_notice]).to include("Successfully invited")
      end

      it "handles usernames with @ symbol and surrounding whitespace", :aggregate_failures do
        stub_mailer(OrganizationInvitationMailer, :invitation_email)

        expect do
          post organization_invite_path(organization.id), params: { username: "@#{invited_user.username}" }
        end.to change(OrganizationMembership, :count).by(1)

        OrganizationMembership.where(user: invited_user, organization: organization).delete_all

        expect do
          post organization_invite_path(organization.id), params: { username: "  #{invited_user.username}  " }
        end.to change(OrganizationMembership, :count).by(1)
      end
    end

    context "when organization is fully trusted" do
      before do
        sign_in_org_admin
        organization.update(fully_trusted: true)
      end

      it "creates an active membership, notifies the user, bypasses rate limits, and redirects", :aggregate_failures do
        seed_pending_invitations(5, base_time: Time.current)
        seed_pending_invitations(5, base_time: 2.days.ago, step: 1.hour)
        allow(OrganizationInvitationMailer).to receive(:with)
        mail_double = stub_mailer(OrganizationMembershipNotificationMailer, :member_added_email)

        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.to change(OrganizationMembership, :count).by(1)

        membership = OrganizationMembership.last
        expect(membership.user).to eq(invited_user)
        expect(membership.organization).to eq(organization)
        expect(membership.type_of_user).to eq("member")
        expect(membership.invitation_token).to be_nil
        expect(OrganizationMembershipNotificationMailer).to have_received(:with).with(membership_id: membership.id)
        expect(mail_double).to have_received(:deliver_now)
        expect(OrganizationInvitationMailer).not_to have_received(:with)
        expect(response).to redirect_to(invitations_settings_path)
        expect(flash[:error]).to be_nil
        expect(flash[:settings_notice]).to include("Successfully added")
      end
    end

    context "when user cannot be invited" do
      before { sign_in_org_admin }

      it "rejects unknown users, existing members, and users with pending invitations", :aggregate_failures do
        expect do
          post organization_invite_path(organization.id), params: { username: "nonexistent" }
        end.not_to change(OrganizationMembership, :count)
        expect(response).to redirect_to(invitations_settings_path)
        expect(flash[:error]).to include("not found")

        membership = create(:organization_membership, user: invited_user, organization: organization,
                                                      type_of_user: "member")
        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.not_to change(OrganizationMembership, :count)
        expect(flash[:error]).to include("already a member")

        membership.update_column(:type_of_user, "pending")
        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.not_to change(OrganizationMembership, :count)
        expect(flash[:error]).to include("already has a pending invitation")
      end
    end

    context "when user is not authorized" do
      let(:regular_user) { other_user }

      before do
        sign_in regular_user
      end

      it "raises authorization error" do
        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when invitation rate limits are reached" do
      before { sign_in_org_admin }

      it "enforces daily and total outstanding invitation limits", :aggregate_failures do
        pending_ids = seed_pending_invitations(10, base_time: 2.days.ago, step: 1.hour)

        # Total outstanding limit reached (0 today, 10 total)
        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.not_to change(OrganizationMembership, :count)
        expect(response).to redirect_to(invitations_settings_path)
        expect(flash[:error]).to include("maximum outstanding invitations", "10")
        expect(flash[:error]).not_to include("daily invitation limit")

        # Total outstanding limit reached with partial daily usage (2 today, 10 total)
        OrganizationMembership.where(id: pending_ids.first(2)).update_all(created_at: Time.current)
        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.not_to change(OrganizationMembership, :count)
        expect(flash[:error]).to include("maximum outstanding invitations", "10")

        # Both limits reached simultaneously: daily limit is checked first (3 today, 10 total)
        OrganizationMembership.where(id: pending_ids[2]).update_all(created_at: Time.current)
        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.not_to change(OrganizationMembership, :count)
        expect(flash[:error]).to include("daily invitation limit", "3")

        # Only daily limit reached (3 today, 3 total)
        OrganizationMembership.where(id: pending_ids.drop(3)).delete_all
        expect do
          post organization_invite_path(organization.id), params: { username: invited_user.username }
        end.not_to change(OrganizationMembership, :count)
        expect(response).to redirect_to(invitations_settings_path)
        expect(flash[:error]).to include("daily invitation limit", "3")
      end
    end
  end

  describe "GET /organizations/confirm_invitation/:token" do
    let(:pending_membership) do
      create(:organization_membership, user: invited_user, organization: organization, type_of_user: "pending")
    end

    context "when user is signed in" do
      before do
        sign_in invited_user
      end

      it "renders the confirmation page and redirects with errors for invalid states", :aggregate_failures do
        get organization_confirm_invitation_path(token: pending_membership.invitation_token)
        expect(response).to have_http_status(:success)
        expect(response.body).to include(organization.name)

        get organization_confirm_invitation_path(token: "invalid-token")
        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to include("Invalid")

        sign_in other_user
        get organization_confirm_invitation_path(token: pending_membership.invitation_token)
        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to include("invited user")

        sign_in invited_user
        pending_membership.update_column(:type_of_user, "member")
        get organization_confirm_invitation_path(token: pending_membership.invitation_token)
        expect(response).to redirect_to(root_path)
        expect(flash[:error]).to include("already been confirmed")
      end
    end

    context "when user is not signed in" do
      it "renders the confirmation page with sign in prompt" do
        get organization_confirm_invitation_path(token: pending_membership.invitation_token)
        expect(response).to have_http_status(:success)
        expect(response.body).to include("Sign In")
      end
    end
  end

  describe "POST /organizations/confirm_invitation/:token" do
    let(:pending_membership) do
      create(:organization_membership, user: invited_user, organization: organization, type_of_user: "pending")
    end

    before do
      sign_in invited_user
    end

    it "confirms a valid pending invitation and ignores invalid or already-confirmed tokens", :aggregate_failures do
      expect do
        post organization_confirm_invitation_path(token: "invalid-token")
      end.not_to change { pending_membership.reload.type_of_user }

      expect do
        post organization_confirm_invitation_path(token: pending_membership.invitation_token)
      end.to change { pending_membership.reload.type_of_user }.from("pending").to("member")
      expect(response).to redirect_to(user_settings_path(:organization))
      expect(flash[:settings_notice]).to include("Successfully joined")

      expect do
        post organization_confirm_invitation_path(token: pending_membership.invitation_token)
      end.not_to change { pending_membership.reload.type_of_user }
    end
  end
end
