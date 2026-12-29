require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/creator_settings/new" do
  before_all { RequestStore.clear! }

  let_it_be(:current_user, refind: true) { create(:user, :creator, :without_profile, profile_image: nil) }
  let_it_be(:non_admin_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:params) do
    { creator_settings_form:
      {
        checked_code_of_conduct: true,
        checked_terms_and_conditions: true,
        community_name: "Climbing Life",
        invite_only_mode: false,
        primary_brand_color_hex: "#000000",
        public: true
      } }
  end

  before do
    allow(Settings::General).to receive(:waiting_on_first_user).and_return(false)
  end

  describe "GET /admin/creator_settings/new" do
    context "when the user is a creator" do
      it "allows the request and renders the setup page", :aggregate_failures do
        sign_in current_user
        get new_admin_creator_setting_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Lovely! Let's set up your Forem.")
      end
    end

    context "when the user is not a creator" do
      it "blocks the request" do
        sign_in non_admin_user
        expect do
          get new_admin_creator_setting_path
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "POST /admin/creator_settings/new" do
    it "allows a creator to complete setup and updates settings admin action taken", :aggregate_failures do
      current_user.update_columns(
        saw_onboarding: false,
        checked_code_of_conduct: false,
        checked_terms_and_conditions: false,
      )
      sign_in current_user

      expect do
        post admin_creator_settings_path, params: params
      end.to change(Settings::General, :admin_action_taken_at)

      current_user.reload
      expect(current_user.saw_onboarding).to be(true)
      expect(current_user.checked_code_of_conduct).to be(true)
      expect(current_user.checked_terms_and_conditions).to be(true)
      expect(response).to redirect_to(:root).and have_http_status(:found)
    end
  end
end
