require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/organization_memberships" do
  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization) }

  before do
    sign_in(admin)
  end

  describe "#create" do
    context "when interacting via a browser" do
      it "validates params and adds a user to an organization", :aggregate_failures do
        expect do
          post admin_organization_memberships_path, params: {
            organization_membership: {
              user_id: user.id,
              type_of_user: :a
            }
          }
        end.to not_change(user.organizations, :count)

        expect(response).to redirect_to(admin_users_path)
        expect(flash[:danger]).to include("does not exist")

        expect do
          post admin_organization_memberships_path, params: {
            organization_membership: {
              user_id: user.id,
              type_of_user: :a,
              organization_id: organization.id
            }
          }
        end.to not_change(user.organizations, :count)

        expect(response).to redirect_to(admin_users_path)
        expect(flash[:danger]).to include("not included in the list")

        expect do
          post admin_organization_memberships_path, params: {
            organization_membership: {
              user_id: user.id,
              type_of_user: :member,
              organization_id: organization.id
            }
          }
        end.to change(user.organizations, :count).by(1)

        expect(response).to redirect_to(admin_users_path)
        expect(flash[:success]).to include("successfully added")
      end
    end

    context "when interacting via ajax" do
      it "validates params and adds a user to an organization", :aggregate_failures do
        expect do
          post admin_organization_memberships_path, params: {
            organization_membership: {
              user_id: user.id,
              type_of_user: :a
            }
          }, xhr: true
        end.to not_change(user.organizations, :count)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to include("does not exist")

        expect do
          post admin_organization_memberships_path, params: {
            organization_membership: {
              user_id: user.id,
              type_of_user: :a,
              organization_id: organization.id
            }
          }, xhr: true
        end.to not_change(user.organizations, :count)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to include("not included in the list")

        expect do
          post admin_organization_memberships_path, params: {
            organization_membership: {
              user_id: user.id,
              type_of_user: :member,
              organization_id: organization.id
            }
          }, xhr: true
        end.to change(user.organizations, :count).by(1)

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["result"]).to include("successfully added")
      end
    end
  end

  describe "#update" do
    let_it_be(:membership, refind: true) do
      create(:organization_membership, user: user, organization: organization, type_of_user: :member)
    end
    let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:other_organization) { create(:organization) }

    it "returns not found for non existing memberships" do
      expect do
        put admin_organization_membership_path(9999), params: {
          organization_membership: {
            type_of_user: :member
          }
        }
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    context "when interacting via a browser" do
      it "validates params, ignores unpermitted foreign keys, and updates type_of_user", :aggregate_failures do
        expect do
          put admin_organization_membership_path(membership.id), params: {
            organization_membership: {
              type_of_user: :a
            }
          }
        end.to not_change { membership.reload.type_of_user }

        expect(response).to redirect_to(admin_user_path(user.id))
        expect(flash[:danger]).to include("not included in the list")

        put admin_organization_membership_path(membership.id), params: {
          organization_membership: {
            type_of_user: :guest,
            user_id: other_user.id
          }
        }

        expect(membership.reload).to have_attributes(user_id: user.id, type_of_user: "guest")

        put admin_organization_membership_path(membership.id), params: {
          organization_membership: {
            type_of_user: :member,
            organization_id: other_organization.id
          }
        }

        expect(membership.reload).to have_attributes(organization_id: organization.id, type_of_user: "member")

        expect do
          put admin_organization_membership_path(membership.id), params: {
            organization_membership: {
              type_of_user: :admin
            }
          }
        end.to change { membership.reload.type_of_user }.from("member").to("admin")

        expect(membership.organization_id).to eq(organization.id)
        expect(user.organizations.count).to eq(1)
        expect(response).to redirect_to(admin_user_path(user.id))
        expect(flash[:success]).to include("successfully updated")
      end
    end

    context "when interacting via ajax" do
      it "validates params, ignores unpermitted foreign keys, and updates type_of_user", :aggregate_failures do
        expect do
          put admin_organization_membership_path(membership.id), params: {
            organization_membership: {
              type_of_user: :a
            }
          }, xhr: true
        end.to not_change { membership.reload.type_of_user }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to include("not included in the list")

        put admin_organization_membership_path(membership.id), params: {
          organization_membership: {
            type_of_user: :guest,
            user_id: other_user.id
          }
        }, xhr: true

        expect(membership.reload).to have_attributes(user_id: user.id, type_of_user: "guest")

        put admin_organization_membership_path(membership.id), params: {
          organization_membership: {
            type_of_user: :member,
            organization_id: other_organization.id
          }
        }, xhr: true

        expect(membership.reload).to have_attributes(organization_id: organization.id, type_of_user: "member")

        expect do
          put admin_organization_membership_path(membership.id), params: {
            organization_membership: {
              type_of_user: :admin
            }
          }, xhr: true
        end.to change { membership.reload.type_of_user }.from("member").to("admin")

        expect(membership.organization_id).to eq(organization.id)
        expect(user.organizations.count).to eq(1)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["result"]).to include("successfully updated")
      end
    end
  end

  describe "#destroy" do
    let_it_be(:membership, refind: true) do
      create(:organization_membership, user: user, organization: organization)
    end

    it "returns not found for non existing memberships" do
      expect do
        delete admin_organization_membership_path(9999)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    context "when interacting via a browser" do
      it "removes the membership of the user from an org", :aggregate_failures do
        expect do
          delete admin_organization_membership_path(membership.id)
        end.to change(user.organizations, :count).by(-1)

        expect(response).to redirect_to(admin_user_path(user.id))
        expect(flash[:success]).to include("successfully removed")
      end
    end

    context "when interacting via ajax" do
      it "removes the membership of the user from an org", :aggregate_failures do
        expect do
          delete admin_organization_membership_path(membership.id), xhr: true
        end.to change(user.organizations, :count).by(-1)

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["result"]).to include("successfully removed")
      end
    end
  end
end
