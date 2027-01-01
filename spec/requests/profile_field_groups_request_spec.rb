require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "ProfileFieldGroups" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:unonboarded_user, refind: true) do
    create(:user, :without_profile, profile_image: nil,
                                    saw_onboarding: false,
                                    checked_code_of_conduct: false,
                                    checked_terms_and_conditions: false)
  end

  describe "GET /profile_field_groups" do
    let_it_be(:group1) { create(:profile_field_group) }
    let_it_be(:group2) { create(:profile_field_group) }

    before_all do
      create(:profile_field, :onboarding, label: "Field 1", profile_field_group: group1)
      create(:profile_field, label: "Field 2", profile_field_group: group1)
      create(:profile_field, label: "Field 3", profile_field_group: group2)
      Profile.refresh_attributes!
    end

    it "returns a successful response with all groups by default", :aggregate_failures do
      sign_in user
      get profile_field_groups_path
      expect(response).to have_http_status :ok

      json_response = JSON.parse(response.body, symbolize_names: true)
      expect(json_response[:profile_field_groups].size).to eq ProfileFieldGroup.all.size
    end

    it "returns only groups and fields enabled for onboarding when onboarding=true", :aggregate_failures do
      sign_in user
      get profile_field_groups_path, params: { onboarding: true }
      json_response = JSON.parse(response.body, symbolize_names: true)
      groups = json_response[:profile_field_groups]
      expect(groups.any? { |g| g[:name] == group1.name }).to be true
      expect(groups.any? { |g| g[:name] == group2.name }).to be false

      group = groups.detect { |g| g[:name] == group1.name }
      expect(group[:profile_fields].size).to eq 1
      field1 = ProfileField.find_by(label: "Field 1")
      expect(group[:profile_fields].first[:id]).to eq field1.id
    end

    context "when onboarding has not been completed" do
      let(:user) { unonboarded_user }

      before { sign_in user }

      it "marks onboarding and both agreements as completed", :aggregate_failures do
        get profile_field_groups_path, params: { onboarding: true }

        expect(response).to have_http_status(:ok)
        expect(user.reload).to have_attributes(
          saw_onboarding: true,
          checked_code_of_conduct: true,
          checked_terms_and_conditions: true,
        )
      end

      it "does not mark onboarding or agreements as completed for a regular request" do
        get profile_field_groups_path

        expect(user.reload).to have_attributes(
          saw_onboarding: false,
          checked_code_of_conduct: false,
          checked_terms_and_conditions: false,
        )
      end
    end

    context "when signed out" do
      it "returns all profile field groups and onboarding fields without updating a user", :aggregate_failures do
        get profile_field_groups_path

        expect(response).to have_http_status(:ok)
        groups = JSON.parse(response.body, symbolize_names: true)[:profile_field_groups]
        expect(groups).to match_array(ProfileFieldGroup.ids.map { |id| include(id: id) })

        get profile_field_groups_path, params: { onboarding: true }

        expect(response).to have_http_status(:ok)
        onboarding_groups = JSON.parse(response.body, symbolize_names: true)[:profile_field_groups]
        expect(onboarding_groups).to contain_exactly(include(id: group1.id))
        expect(onboarding_groups.first[:profile_fields]).to contain_exactly(
          include(id: ProfileField.find_by!(label: "Field 1").id),
        )
      end
    end
  end
end
