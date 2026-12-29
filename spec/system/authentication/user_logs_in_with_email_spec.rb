require "rails_helper"

RSpec.describe "Authenticating with Email" do
  let(:sign_up_link) { "Sign up with Email" }

  before do
    # rubocop:disable RSpec/ReceiveMessages
    allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
    allow(Settings::Authentication).to receive(:allow_email_password_login).and_return(true)
    # rubocop:enable RSpec/ReceiveMessages
    allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
    # rubocop:disable RSpec/AnyInstance
    allow_any_instance_of(ProfileImageUploader).to receive(:download!)
    # rubocop:enable RSpec/AnyInstance
  end

  context "when a user is new" do
    let(:user) { build(:user, saw_onboarding: false) }

    context "when using valid credentials" do
      def sign_up_user
        visit sign_up_path(state: "new-user")
        click_on(sign_up_link, match: :first)

        fill_in_user(user)
        click_on("Sign up", match: :first)
      end

      it "creates a new user, redirects to email confirmation, and displays the decoded email", :aggregate_failures do
        decoded_email = user.email.sub("@", "+something@")
        user.email = decoded_email

        expect do
          sign_up_user
        end.to change(User, :count).by(1)

        expect(page).to have_current_path("/confirm-email", ignore_query: true)
        expect(page).to have_text(decoded_email)
      end
    end
  end

  context "when a user already exists" do
    let(:password) { Faker::Internet.password(min_length: 8) }
    let(:user) do
      create(:user, :without_profile, profile_image: nil, password: password, password_confirmation: password)
    end

    after do
      sign_out user
    end

    context "when using valid credentials" do
      it "logs in via the email form and redirects to the feed" do
        visit sign_up_path
        log_in_user(user)

        expect(page).to have_current_path("/?signin=true")
      end
    end
  end

  def fill_in_user(user)
    attach_file(File.expand_path("./spec/fixtures/files/podcast.png"))
    fill_in("user_name", with: user.name)
    fill_in("user_username", with: user.username)
    fill_in("user_email", with: user.email)
    fill_in("user_password", with: "12345678")
    fill_in("user_password_confirmation", with: "12345678")
  end

  def log_in_user(user)
    within("#sign-in-password-form") do
      fill_in("user_email", with: user.email)
      fill_in("user_password", with: user.password)
      click_on("Log in")
    end
  end
end
