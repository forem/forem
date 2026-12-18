require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "UserOrganization" do
  # Re-fetch the user after each rollback to avoid carrying cached associations between examples.
  let_it_be(:user, refind: true) do
    # Group setup runs before the per-example subforem reset.
    RequestStore.clear!
    create(:user)
  end

  let(:organization) { create(:organization, secret: SecureRandom.hex(50)) }
  let(:other_user) { create(:user) }
  let(:membership_params) { { user_id: other_user.id, organization_id: organization.id } }
  let(:org_params) { build(:organization).attributes }

  before { sign_in user }

  def add_membership(member, role)
    # The membership factory disables the model's after_create callback globally.
    organization.organization_memberships.create!(user: member, type_of_user: role)
  end

  context "when joining an org" do
    it "creates an organization_membership association" do
      post "/users/join_org", params: { org_secret: organization.secret }
      org_membership = organization.organization_memberships.sole
      expect(org_membership.persisted?).to be true
      expect(org_membership.user).to eq user
      expect(org_membership.organization).to eq organization
      expect(org_membership.type_of_user).to eq "member"
    end

    it "shows an error message if secret is invalid" do
      post "/users/join_org", params: { org_secret: "NOT SECRET" }
      expect(flash[:error]).to eq "The given organization secret was invalid."
    end

    it "shows an error message if org_secret param is missing or blank" do
      post "/users/join_org"
      expect(response).to redirect_to("/settings/organization")
      expect(flash[:error]).to eq "The given organization secret was invalid."
    end

    it "correctly strips the secret of the org_secret param" do
      post "/users/join_org", params: { org_secret: "#{organization.secret}     " }
      expect(OrganizationMembership.exists?(user: user, organization: organization)).to be true
    end
  end

  context "when creating a new org" do
    let(:rate_limiter) { RateLimitChecker.new(user) }
    let(:create_org) { post "/organizations", params: { organization: org_params } }

    before do
      org_params["profile_image"] = Rack::Test::UploadedFile.new(
        Rails.root.join("app/assets/images/android-icon-36x36.png"), "image/jpeg"
      )
      allow(RateLimitChecker).to receive(:new).and_return(rate_limiter)
      allow(rate_limiter).to receive(:limit_by_action).and_return(false)
    end

    it "creates an admin membership and redirects to the new organization settings page", :aggregate_failures do
      create_org
      new_org = Organization.find_by!(slug: org_params["slug"])
      org_membership = new_org.organization_memberships.sole
      expect(org_membership.persisted?).to be true
      expect(org_membership.user).to eq user
      expect(org_membership.organization).to eq new_org
      expect(org_membership.type_of_user).to eq "admin"
      expect(response).to have_http_status :found
      expect(response.redirect_url).to include "/#{new_org.slug}/settings"
    end

    it "returns a too_many_requests response if the rate limit is reached" do
      allow(rate_limiter).to receive(:limit_by_action).and_return(true)

      create_org

      expect(response).to have_http_status(:too_many_requests)
      expected_retry_after = RateLimitChecker::ACTION_LIMITERS.dig(:organization_creation, :retry_after)
      expect(response.headers["Retry-After"]).to eq(expected_retry_after)
    end
  end

  it "returns error if profile image file name is too long" do
    image = fixture_file_upload("800x600.png", "image/png")
    allow(image).to receive(:original_filename).and_return("#{'a_very_long_filename' * 15}.png")
    org_params["profile_image"] = image

    post "/organizations", params: { organization: org_params }
    expect(response.body).to include("filename too long")
  end

  it "returns error if profile image is not a file" do
    org_params["profile_image"] = "A String"

    post "/organizations", params: { organization: org_params }
    expect(response.body).to include("invalid file type")
  end

  it "removes the membership when leaving an organization" do
    add_membership(user, "member")

    post "/users/leave_org/#{organization.id}"

    expect(OrganizationMembership.exists?(user: user, organization: organization)).to be false
  end

  context "when adding an org admin" do
    it "promotes the existing membership and grants admin access", :aggregate_failures do
      add_membership(user, "admin")
      membership = add_membership(other_user, "member")

      post "/users/add_org_admin", params: membership_params

      expect(other_user.org_admin?(organization)).to be(true)
      expect(membership.reload).to be_persisted
      expect(membership.user_id).to eq(other_user.id)
      expect(membership.organization_id).to eq(organization.id)
      expect(membership.type_of_user).to eq("admin")
    end

    it "denies a regular member trying to promote a nonmember" do
      add_membership(user, "member")

      expect { post "/users/add_org_admin", params: membership_params }.to raise_error Pundit::NotAuthorizedError
    end

    it "denies a regular member trying to promote another active member", :aggregate_failures do
      add_membership(user, "member")
      membership = add_membership(other_user, "member")

      expect { post "/users/add_org_admin", params: membership_params }.to raise_error Pundit::NotAuthorizedError
      expect(membership.reload.type_of_user).to eq("member")
    end

    it "denies promotion of a pending invitee", :aggregate_failures do
      add_membership(user, "admin")
      pending_membership = add_membership(other_user, "pending")

      expect { post "/users/add_org_admin", params: membership_params }.to raise_error Pundit::NotAuthorizedError
      expect(pending_membership.reload.type_of_user).to eq("pending")
    end
  end

  context "when removing an org admin" do
    it "revokes admin access and demotes the existing membership", :aggregate_failures do
      add_membership(user, "admin")
      membership = add_membership(other_user, "admin")

      post "/users/remove_org_admin", params: membership_params

      expect(other_user.org_admin?(organization.id)).to be false
      expect(membership.reload.type_of_user).to eq("member")
    end

    it "denies a regular member trying to demote an admin", :aggregate_failures do
      add_membership(user, "member")
      membership = add_membership(other_user, "admin")

      expect { post "/users/remove_org_admin", params: membership_params }.to raise_error Pundit::NotAuthorizedError
      expect(membership.reload.type_of_user).to eq("admin")
    end
  end

  context "when deleting an organization" do
    context "when signed in as org_admin" do
      before { add_membership(user, "admin") }

      it "schedules deletion and redirects to settings with a notice", :aggregate_failures do
        sidekiq_assert_enqueued_with(job: Organizations::DeleteWorker, args: [organization.id, user.id, true]) do
          delete organization_path(organization.id)
        end

        notice_text = "Your organization: \"#{organization.name}\" deletion is scheduled. " \
                      "You'll be notified when it's deleted."
        expect(flash[:settings_notice]).to include(notice_text)
        expect(response).to redirect_to(user_settings_path(:organization))
      end

      it "does not delete the organization if the organization has an article associated to it" do
        create(:article, user: user, organization: organization)
        sidekiq_assert_not_enqueued_with(job: Organizations::DeleteWorker) do
          delete organization_path(organization.id)
        end
      end

      it "does not delete the organization if the organization has more than one member" do
        add_membership(other_user, "member")
        sidekiq_assert_not_enqueued_with(job: Organizations::DeleteWorker) do
          delete organization_path(organization.id)
        end
      end

      it "does not delete the organization if the organization has credits" do
        Credit.add_to(organization, 1)
        sidekiq_assert_not_enqueued_with(job: Organizations::DeleteWorker) do
          delete organization_path(organization.id)
        end
      end
    end

    it "refuses deletion by a member and redirects to settings with an error", :aggregate_failures do
      add_membership(user, "member")
      sidekiq_assert_not_enqueued_with(job: Organizations::DeleteWorker) do
        delete organization_path(organization.id)
      end

      expect(flash[:error]).to include("Your organization was not deleted")
      expect(response).to redirect_to(user_settings_path(:organization))
    end

    it "does not delete the organization if the user is not a part of the org" do
      sidekiq_assert_not_enqueued_with(job: Organizations::DeleteWorker) do
        delete organization_path(organization.id)
      end
    end

    it "returns not_found when deleting a missing organization" do
      expect { delete organization_path("nonexistent") }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  context "when organization does not exist" do
    it "rejects missing organization_id safely across org membership endpoints", :aggregate_failures do
      missing_params = { user_id: other_user.id, organization_id: -1 }

      expect { post "/users/leave_org/-1" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { post "/users/add_org_admin", params: missing_params }.to raise_error(Pundit::NotAuthorizedError)
      expect { post "/users/remove_org_admin", params: missing_params }.to raise_error(Pundit::NotAuthorizedError)
      expect { post "/users/remove_from_org", params: missing_params }.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  context "when not signed in" do
    before { sign_out user }

    it "requires authentication for user and organization mutation endpoints", :aggregate_failures do
      post "/organizations", params: { organization: org_params }
      expect(response).to redirect_to(new_magic_link_path)

      delete organization_path(organization.id)
      expect(response).to redirect_to(new_magic_link_path)

      post "/users/leave_org/#{organization.id}"
      expect(response).to redirect_to(new_magic_link_path)

      post "/users/add_org_admin", params: membership_params
      expect(response).to redirect_to(new_magic_link_path)

      post "/users/remove_org_admin", params: membership_params
      expect(response).to redirect_to(new_magic_link_path)

      post "/users/remove_from_org", params: membership_params
      expect(response).to redirect_to(new_magic_link_path)

      post "/users/remove_org_admin", params: membership_params, as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
