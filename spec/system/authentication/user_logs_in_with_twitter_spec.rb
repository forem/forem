require "rails_helper"

RSpec.describe "Authenticating with Twitter" do
  let(:sign_in_link) { "Continue with Twitter" }

  before do
    omniauth_mock_twitter_payload
    allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)
  end

  context "when a user is new" do
    context "when using valid credentials" do
      it "creates and remembers a new user, logs in, and redirects to the onboarding", :aggregate_failures do
        expect do
          visit sign_up_path
          click_on(sign_in_link, match: :first)
        end.to change(User, :count).by(1)

        expect(page).to have_current_path("/onboarding?referrer=none")
        expect(page.html).to include("onboarding-container")

        user = User.last

        expect(user.remember_token).to be_present
        expect(user.remember_created_at).to be_present
      end
    end

    context "when using invalid credentials" do
      before do
        omniauth_setup_invalid_credentials(:twitter)

        allow(ForemStatsClient).to receive(:increment)
      end

      after do
        OmniAuth.config.on_failure = OmniauthHelpers.const_get(:OMNIAUTH_DEFAULT_FAILURE_HANDLER)
      end

      it "does not create a new user or log in and notifies Datadog", :aggregate_failures do
        omniauth_setup_authentication_error(nil)

        expect do
          visit sign_up_path
          click_on(sign_in_link, match: :first)
        end.not_to change(User, :count)

        expect(page).to have_current_path("/users/sign_in")
        expect(page).to have_button(sign_in_link)

        args = omniauth_failure_args(nil, "twitter", "{}")
        expect(ForemStatsClient).to have_received(:increment).with(
          "omniauth.failure", *args
        )
      end
    end
  end

  context "when a user already exists" do
    let!(:auth_payload) { OmniAuth.config.mock_auth[:twitter] }
    let(:user) { create(:user, :with_identity, identities: [:twitter]) }

    before do
      auth_payload.info.email = user.email
    end

    context "when using valid credentials" do
      it "logs in, redirects when already signed in, and renders the twitter icon on the profile",
         :aggregate_failures do
        visit sign_up_path
        click_on(sign_in_link, match: :first)

        expect(page).to have_current_path("/?signin=true")

        visit user_twitter_omniauth_authorize_path

        expect(page).to have_current_path("/?signin=true")

        visit user_profile_path(user.username)

        expect(page).to have_css("svg.crayons-icon.shrink-0", text: "twitter website")
      end
    end
  end

  context "when community is in invite-only mode" do
    before do
      allow(ForemInstance).to receive(:invitation_only?).and_return(true)
    end

    it "doesn't present the authentication option" do
      visit sign_up_path(state: "new-user")
      expect(page).to have_no_text(sign_in_link)
      expect(page).to have_text("invite only")
    end
  end
end
