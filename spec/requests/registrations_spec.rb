require "rails_helper"

RSpec.describe "Registrations" do
  let(:user) { create(:user, :without_profile, profile_image: nil) }

  around do |example|
    old_secret = ENV.fetch("FOREM_OWNER_SECRET", nil)
    ENV["FOREM_OWNER_SECRET"] = nil
    example.run
  ensure
    ENV["FOREM_OWNER_SECRET"] = old_secret
  end

  describe "Log In" do
    context "when not logged in" do
      it "shows the sign in page with single sign on options" do
        get sign_up_path

        Authentication::Providers.enabled.each do |provider_name|
          provider = Authentication::Providers.get!(provider_name)

          expect(response.body).to include("Continue with #{provider.official_name}")
        end
      end

      it "only shows the single sign on options if they are present" do
        allow(Authentication::Providers).to receive(:enabled).and_return([])
        allow(Settings::Authentication).to receive(:allow_email_password_login).and_return(false)

        get sign_up_path

        expect(response.body).not_to include("Have a password? Log in")
      end
    end

    context "when email login is enabled in /admin/customization/config" do
      before do
        allow(Settings::Authentication).to receive(:allow_email_password_login).and_return(true)
      end

      it "shows the sign in text for password based authentication" do
        get sign_up_path

        expect(response.body).to include("By signing in")
      end
    end

    context "when email login is disabled in /admin/customization/config" do
      before do
        allow(Settings::Authentication).to receive(:allow_email_password_login).and_return(false)
      end

      it "does not show the sign in text for password based authentication" do
        get sign_up_path

        expect(response.body).not_to include("Have a password? Log in")
      end
    end

    context "when logged in" do
      it "redirects to main feed" do
        sign_in user

        get sign_up_path
        expect(response).to redirect_to("/?signin=true")
      end

      it "redirects to a safe relative redirect_uri including paths sharing a prefix with /enter",
         :aggregate_failures do
        sign_in user

        get sign_up_path, params: { redirect_uri: "/org/example-article?comments_sort=top" }
        expect(response).to redirect_to("/org/example-article?comments_sort=top")

        get sign_up_path, params: { redirect_uri: "/enterprises/hackathon-guide" }
        expect(response).to redirect_to("/enterprises/hackathon-guide")
      end

      it "ignores unsafe or auth redirect_uri values", :aggregate_failures do
        sign_in user

        unsafe_uris = [
          "https://evil.example.com/phish",
          "//evil.example.com/phish",
          "/\\evil.example.com",
          "/enter",
          "/enter/subpath",
          "/signout_confirm",
        ]
        unsafe_uris.each do |unsafe|
          get sign_up_path, params: { redirect_uri: unsafe }
          expect(response).to redirect_to("/?signin=true")
        end
      end
    end

    context "when not logged in with a safe redirect_uri" do
      it "stores the redirect_uri as the post-login destination" do
        get sign_up_path, params: { redirect_uri: "/org/example-article" }

        expect(response).to have_http_status(:ok)
        expect(session["user_return_to"]).to eq("/org/example-article")
      end

      it "does not store an unsafe redirect_uri" do
        get sign_up_path, params: { redirect_uri: "https://evil.example.com/phish" }

        expect(response).to have_http_status(:ok)
        expect(session["user_return_to"]).to be_nil
      end

      it "preserves a safe redirect_uri on account-switch links and omits unsafe values", :aggregate_failures do
        get sign_up_path, params: { state: "new-user", redirect_uri: "/mlh/hackathon-guide" }
        doc = Nokogiri::HTML(response.body)
        login_switch = doc.css(".registration__actions a[href*='/enter']").detect do |a|
          a["href"].exclude?("state=email_signup")
        end
        expect(Rack::Utils.parse_nested_query(URI.parse(login_switch["href"]).query)["redirect_uri"])
          .to eq("/mlh/hackathon-guide")

        get sign_up_path, params: { redirect_uri: "/mlh/hackathon-guide" }
        doc = Nokogiri::HTML(response.body)
        signup_switch = doc.at_css("#sign-in-password-form a[href*='state=new-user']")
        expect(Rack::Utils.parse_nested_query(URI.parse(signup_switch["href"]).query)["redirect_uri"])
          .to eq("/mlh/hackathon-guide")

        get sign_up_path, params: { state: "new-user", redirect_uri: "https://evil.example.com/phish" }
        doc = Nokogiri::HTML(response.body)
        login_switch = doc.css(".registration__actions a[href*='/enter']").detect do |a|
          a["href"].exclude?("state=email_signup")
        end
        expect(Rack::Utils.parse_nested_query(URI.parse(login_switch["href"]).query)).not_to have_key("redirect_uri")
      end
    end

    context "when subforem redirect conditions are met" do
      let!(:default_subforem) { create(:subforem) }
      let!(:subforem) { create(:subforem) }
      let!(:root_subforem) { create(:subforem, root: true) }

      before do
        allow(RequestStore).to receive(:store).and_return(
          subforem_id: subforem.id,
          default_subforem_id: default_subforem.id,
          root_subforem_id: root_subforem.id,
        )
      end

      it "redirects to the subforem enter path with the provided state", :aggregate_failures do
        get sign_up_path, params: { state: "new-user" }, headers: { "HTTP_HOST" => subforem.domain.to_s }
        expected_url = URL.url("/enter?state=new-user", root_subforem)
        expect(response).to redirect_to(expected_url)
        expect(response).to have_http_status(:moved_permanently)
      end

      it "serializes state and redirect_uri safely as separate query parameters", :aggregate_failures do
        raw_state = "new-user&redirect_uri=https://evil.example"
        get sign_up_path,
            params: { state: raw_state, redirect_uri: "/mlh/hackathon-guide" },
            headers: { "HTTP_HOST" => subforem.domain.to_s }

        expect(response).to have_http_status(:moved_permanently)
        redirect_uri = URI.parse(response.location)
        query = Rack::Utils.parse_nested_query(redirect_uri.query)
        expect(query["state"]).to eq(raw_state)
        expect(query["redirect_uri"]).to eq("/mlh/hackathon-guide")
      end
    end

    context "when subforem_id is set but subforem record is not found" do
      let!(:subforem) { create(:subforem) }

      before do
        allow(RequestStore).to receive(:store).and_return(
          subforem_id: subforem.id,
          default_subforem_id: subforem.id,
          root_subforem_id: subforem.id + 1,
        )
      end

      it "falls through and renders the normal sign up page", :aggregate_failures do
        get sign_up_path, params: { state: "new-user" }, headers: { "HTTP_HOST" => subforem.domain.to_s }
        # The sign up page should render the email sign up option
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Already have an account?")
      end
    end
  end

  describe "Create Account" do
    context "when email registration allowed" do
      before do
        allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(ProfileImageUploader).to receive(:download!)
      end

      it "shows the sign in page with email option and login link", :aggregate_failures do
        get sign_up_path, params: { state: "new-user" }

        expect(response.body).to include("Sign up with Email")
        expect(response.body).to include("Already have an account? <a href=\"/enter\">Log in</a>")
      end

      it "persists uploaded image" do
        name = "test"
        image_path = Rails.root.join("spec/support/fixtures/images/image1.jpeg")
        post users_path, params: {
          user: {
            name: name,
            username: "username",
            email: "yo@whatup.com",
            password: "password",
            password_confirmation: "password",
            profile_image: Rack::Test::UploadedFile.new(image_path, "image/jpeg")
          }
        }
        expect(File.read(User.last.profile_image.file.file)).to eq(File.read(image_path))
      end

      it "creates a user with a random profile image if none was uploaded", :aggregate_failures do
        allow(Images::ProfileImageGenerator).to receive(:call).and_call_original
        name = "test"
        post users_path, params: {
          user: {
            name: name,
            username: "username",
            email: "yo@whatup.com",
            password: "password",
            password_confirmation: "password"
          }
        }

        created_user = User.find_by(name: name)
        expect(created_user.persisted?).to be true
        expect(created_user.profile_image.file).to be_present
        expect(Images::ProfileImageGenerator).to have_received(:call).once
      end
    end

    context "when email registration not allowed" do
      before { allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(false) }

      it "does not show email sign up option" do
        get sign_up_path, params: { state: "new-user" }

        expect(response.body).not_to include("Sign up with Email")
      end
    end

    context "when email registration allowed and captcha required" do
      before do
        allow_any_instance_of(ProfileImageUploader).to receive(:download!)
        # rubocop:disable RSpec/ReceiveMessages
        allow(Settings::Authentication).to receive(:recaptcha_secret_key).and_return("someSecretKey")
        allow(Settings::Authentication).to receive(:recaptcha_site_key).and_return("someSiteKey")
        allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
        allow(Settings::Authentication).to receive(:require_captcha_for_email_password_registration).and_return(true)
        # rubocop:enable RSpec/ReceiveMessages
      end

      it "displays the captcha box on email signup page" do
        get sign_up_path, params: { state: "email_signup" }

        expect(response.body).to include("recaptcha-tag-container")
      end
    end

    context "when going through the Creator Onboarding flow" do
      before do
        allow(Settings::General).to receive(:waiting_on_first_user).and_return(true)
        allow(Settings::UserExperience).to receive(:public).and_return(false)
      end

      it "renders the creator onboarding form" do
        get root_path
        expect(response.body).to include(CGI.escapeHTML("Let's start your Forem journey!"))
        expect(response.body).to include("Create your admin account first")
      end
    end
  end

  describe "GET /users/signup" do
    context "when site is in waiting_on_first_user state" do
      before do
        allow(Settings::General).to receive(:waiting_on_first_user).and_return(true)
        ENV["FOREM_OWNER_SECRET"] = "test"
      end

      after do
        ENV["FOREM_OWNER_SECRET"] = nil
      end

      it "auto-populates forem_owner_secret if included in querystring params" do
        get new_user_registration_path(forem_owner_secret: ENV.fetch("FOREM_OWNER_SECRET", nil))
        expect(response.body).not_to include("New Forem Secret")
        expect(response.body).to include(ENV.fetch("FOREM_OWNER_SECRET", nil))
      end

      it "shows forem_owner_secret field if it's not included in querystring params" do
        get new_user_registration_path
        expect(response.body).to include("New Forem Secret")
      end
    end
  end

  describe "POST /users" do
    before do
      allow(Images::ProfileImageGenerator).to receive(:call) do
        Rails.root.join("app/assets/images/1.png").open
      end
    end

    def mock_recaptcha_verification
      allow_any_instance_of(RegistrationsController).to(
        receive(:recaptcha_verified?).and_return(true),
      )
      # rubocop:enable RSpec/AnyInstance
    end

    context "when site is not configured to accept email registration" do
      before do
        allow(Settings::Authentication)
          .to receive(:allow_email_password_registration).and_return(false)
      end

      it "disallows communities where email registration is not allowed" do
        expect { post "/users" }.to raise_error Pundit::NotAuthorizedError
      end
    end

    context "when site is configured to accept email registration" do
      before do
        allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(ProfileImageUploader).to receive(:download!)
      end

      it "does not raise disallowed or create a user when params are invalid", :aggregate_failures do
        expect { post "/users" }.not_to raise_error
        expect(User.all.size).to be 0
      end

      it "creates and registers a user in good standing, logs them in, and redirects to root", :aggregate_failures do
        user_attributes = { name: "test #{rand(10)}", username: "haha_#{rand(10)}", email: "yoooo#{rand(100)}@yo.co" }

        post "/users", params: {
          user: { **user_attributes, password: "PaSSw0rd_yo000", password_confirmation: "PaSSw0rd_yo000" }
        }

        expect(User.all.size).to be 1
        new_user = User.last
        expect(new_user).to have_attributes(user_attributes)
        expect(new_user.registered).to be true
        expect(new_user.registered_at).not_to be_nil
        expect(new_user).not_to be_limited
        expect(controller.current_user).to eq(new_user)
        expect(response).to redirect_to(root_path)
      end

      it "registeres a user with appropriate subforem", :aggregate_failures do
        subforem = create(:subforem)
        post "/users",
             params: {
               user: { name: "test #{rand(10)}",
                       username: "haha_#{rand(10)}",
                       email: "yoooo#{rand(100)}@yo.co",
                       password: "PaSSw0rd_yo000",
                       password_confirmation: "PaSSw0rd_yo000" }
             },
             headers: { "HOST" => subforem.domain.to_s }
        new_user = User.last
        expect(new_user.registered).to be true
        expect(new_user.registered_at).not_to be_nil
        expect(new_user).not_to be_limited
        expect(new_user.onboarding_subforem_id).to eq(subforem.id)
      end

      it "limits the user if the admins have set new user status to limited", :aggregate_failures do
        allow(Settings::Authentication).to receive(:new_user_status).and_return("limited")
        user_attributes = { name: "Limited User", username: "limited_user", email: "limited@example.com" }

        post "/users", params:
          { user: { **user_attributes, password: "Passw0rd!", password_confirmation: "Passw0rd!" } }

        new_user = User.last
        expect(new_user.registered).to be true
        expect(new_user.registered_at).not_to be_nil
        expect(new_user).to be_limited
      end

      it "does not create user with password confirmation mismatch" do
        post "/users", params:
        { user: { name: "test #{rand(100)}",
                  username: "haha_#{rand(100)}",
                  email: "yoooo#{rand(100)}@yo.co",
                  password: "PaSSw0rd_yo000",
                  password_confirmation: "PaSSw0rd_yo000ooooooo" } }
        expect(User.all.size).to be 0
      end

      it "does not create user with no email address" do
        post "/users", params:
        { user: { name: "test #{rand(10)}",
                  username: "haha_#{rand(10)}",
                  email: "",
                  password: "PaSSw0rd_yo000",
                  password_confirmation: "PaSSw0rd_yo000" } }
        expect(User.all.size).to be 0
      end

      it "renders the registration form with validation errors when a concurrent signup hits RecordNotUnique" do
        existing_user = create(:user, :without_profile, profile_image: nil, email: "duplicate@example.com")
        allow_any_instance_of(User).to receive(:save).and_raise(
          ActiveRecord::RecordNotUnique.new(
            'PG::UniqueViolation: ERROR:  duplicate key value violates unique constraint "index_users_on_email"',
          ),
        )

        expect do
          post "/users", params: {
            user: {
              name: "Concurrent User",
              username: "concurrent_user",
              email: existing_user.email,
              password: "PaSSw0rd_yo000",
              password_confirmation: "PaSSw0rd_yo000"
            }
          }
        end.not_to raise_error

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Email has already been taken")
      end

      it "adds a fallback email error when RecordNotUnique revalidation finds no errors" do
        allow_any_instance_of(User).to receive(:save).and_raise(
          ActiveRecord::RecordNotUnique.new(
            'PG::UniqueViolation: ERROR:  duplicate key value violates unique constraint "index_users_on_email"',
          ),
        )
        allow_any_instance_of(User).to receive(:validate).and_return(true)

        post "/users", params: {
          user: {
            name: "Concurrent User",
            username: "concurrent_user",
            email: "unique@example.com",
            password: "PaSSw0rd_yo000",
            password_confirmation: "PaSSw0rd_yo000"
          }
        }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Email has already been taken")
      end
    end

    context "when email registration is allowed and confirmation is required" do
      before do
        allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
        allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
        allow_any_instance_of(ProfileImageUploader).to receive(:download!)
      end

      it "registers the user but does not log them in", :aggregate_failures do
        user_attributes = { name: "Confirm User", username: "confirm_user", email: "confirm@example.com" }

        post "/users", params:
          { user: { **user_attributes, password: "Passw0rd!", password_confirmation: "Passw0rd!" } }

        new_user = User.last
        expect(new_user.registered).to be true
        expect(new_user.registered_at).not_to be_nil
        expect(new_user).not_to be_limited
        expect(controller.current_user).to be_nil
        expect(response).to redirect_to(confirm_email_path(email: user_attributes[:email]))
      end

      it "also limits the user first if the admins have set new user status to limited", :aggregate_failures do
        allow(Settings::Authentication).to receive(:new_user_status).and_return("limited")
        user_attributes = { name: "Limited Confirm", username: "limited_confirm", email: "limited_confirm@example.com" }

        post "/users", params:
          { user: { **user_attributes, password: "Passw0rd!", password_confirmation: "Passw0rd!" } }

        new_user = User.last
        expect(new_user).to be_limited
        expect(controller.current_user).to be_nil
        expect(response).to redirect_to(confirm_email_path(email: user_attributes[:email]))
      end
    end

    context "when email registration allowed and email allow list empty" do
      before do
        allow_any_instance_of(ProfileImageUploader).to receive(:download!)
        # rubocop:disable RSpec/ReceiveMessages
        allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
        allow(Settings::Authentication).to receive(:allowed_registration_email_domains).and_return([])
        # rubocop:enable RSpec/ReceiveMessages
      end

      it "creates user when email in allow list" do
        post "/users", params:
        { user: { name: "royal #{rand(10)}",
                  username: "magoo_#{rand(10)}",
                  email: "queenelizabeth@dev.to",
                  password: "PaSSw0rd_yo000",
                  password_confirmation: "PaSSw0rd_yo000" } }
        expect(User.all.size).to be 1
      end
    end

    context "when email registration allowed and email allow list present" do
      before do
        allow_any_instance_of(ProfileImageUploader).to receive(:download!)
        # rubocop:disable RSpec/ReceiveMessages
        allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
        allow(Settings::Authentication).to receive(:allowed_registration_email_domains).and_return(["dev.to",
                                                                                                    "forem.com"])
        # rubocop:enable RSpec/ReceiveMessages
      end

      it "does not create user when email not in allow list" do
        post "/users", params:
        { user: { name: "ronald #{rand(10)}",
                  username: "mcdonald_#{rand(10)}",
                  email: "ronald@mcdonald.com",
                  password: "PaSSw0rd_yo000",
                  password_confirmation: "PaSSw0rd_yo000" } }
        expect(User.all.size).to be 0
      end

      it "does not create user when encoded-word email passes the raw domain allow list" do
        allow(Settings::Authentication).to receive(:allowed_registration_email_domains).and_return(["company.com"])

        post "/users", params:
        { user: { name: "attacker #{rand(10)}",
                  username: "attacker_#{rand(10)}",
                  email: "=?utf-8?q?test=40attacker.com=3e?=@company.com",
                  password: "PaSSw0rd_yo000",
                  password_confirmation: "PaSSw0rd_yo000" } }
        expect(User.all.size).to be 0
      end

      it "creates user when email in allow list" do
        post "/users", params:
        { user: { name: "royal #{rand(10)}",
                  username: "magoo_#{rand(10)}",
                  email: "queenelizabeth@dev.to",
                  password: "PaSSw0rd_yo000",
                  password_confirmation: "PaSSw0rd_yo000" } }
        expect(User.all.size).to be 1
      end
    end

    context "when Forem instance configured to accept email registration AND require captcha" do
      before do
        allow_any_instance_of(ProfileImageUploader).to receive(:download!)
        # rubocop:disable RSpec/ReceiveMessages
        allow(Settings::Authentication).to receive(:recaptcha_secret_key).and_return("someSecretKey")
        allow(Settings::Authentication).to receive(:recaptcha_site_key).and_return("someSiteKey")
        allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
        allow(Settings::Authentication).to receive(:require_captcha_for_email_password_registration).and_return(true)
        # rubocop:enable RSpec/ReceiveMessages
      end

      it "creates user when valid params passed and recaptcha completed" do
        mock_recaptcha_verification
        post "/users", params:
          { user: { name: "test #{rand(10)}",
                    username: "haha_#{rand(10)}",
                    email: "yoooo#{rand(100)}@yo.co",
                    password: "PaSSw0rd_yo000",
                    password_confirmation: "PaSSw0rd_yo000" } }
        expect(User.all.size).to be 1
      end

      it "does not create user when valid params passed BUT recaptcha incomplete" do
        post "/users", params:
          { user: { name: "test #{rand(10)}",
                    username: "haha_#{rand(10)}",
                    email: "yoooo#{rand(100)}@yo.co",
                    password: "PaSSw0rd_yo000",
                    password_confirmation: "PaSSw0rd_yo000" } }
        expect(User.all.size).to be 0
        expect(response).to redirect_to("/users/sign_up?state=email_signup")

        follow_redirect!
        expect(response.body).to include("You must complete the recaptcha")
      end
    end

    context "when site is in waiting_on_first_user state" do
      before do
        allow_any_instance_of(ProfileImageUploader).to receive(:download!)
        allow(Settings::General).to receive(:waiting_on_first_user).and_return(true)
        ENV["FOREM_OWNER_SECRET"] = nil
      end

      after do
        ENV["FOREM_OWNER_SECRET"] = nil
      end

      it "does not raise disallowed" do
        expect { post "/users" }.not_to raise_error
      end

      # A fresh production database never stores this setting (db/seeds.rb
      # returns early in production), so its value comes from the default,
      # `!User.exists?`, which turns false as soon as the first user is saved.
      it "grants creator roles when the setting falls back to its default", :aggregate_failures do
        allow(Settings::General).to receive(:waiting_on_first_user).and_call_original
        expect(Settings::General.where(var: "waiting_on_first_user")).not_to exist
        expect(User).not_to exist

        post "/users", params:
          { user: { name: "first user",
                    username: "first_user",
                    email: "first@example.com",
                    password: "PaSSw0rd_yo000",
                    password_confirmation: "PaSSw0rd_yo000" } }

        first_user = User.find_by(email: "first@example.com")
        expect(first_user).to be_creator
        expect(first_user).to be_super_admin
        expect(first_user).to be_trusted
        expect(response).to redirect_to(new_admin_creator_setting_path)
        expect(Settings::General.waiting_on_first_user).to be false
      end

      it "rolls back the first signup when mascot creation fails, so a retry gets creator roles",
         :aggregate_failures do
        allow(Settings::General).to receive(:waiting_on_first_user).and_call_original
        params = { user: { name: "first user",
                           username: "first_user",
                           email: "first@example.com",
                           password: "PaSSw0rd_yo000",
                           password_confirmation: "PaSSw0rd_yo000" } }
        allow(Users::CreateMascotAccount).to receive(:call).and_raise(ActiveRecord::RecordInvalid)

        expect { post "/users", params: params }.to raise_error(ActiveRecord::RecordInvalid)
        expect(User).not_to exist
        expect(Settings::General.where(var: "waiting_on_first_user")).not_to exist

        allow(Users::CreateMascotAccount).to receive(:call).and_call_original
        post "/users", params: params

        first_user = User.find_by(email: "first@example.com")
        expect(first_user).to be_creator
        expect(first_user).to be_super_admin
        expect(response).to redirect_to(new_admin_creator_setting_path)
        expect(Settings::General.mascot_user_id).to eq(User.mascot_account.id)
      end

      it "does not grant creator roles to a second signup after the first one claimed them", :aggregate_failures do
        create(:user)
        Settings::General.unscoped.create!(var: "waiting_on_first_user", value: false)

        post "/users", params:
          { user: { name: "second user",
                    username: "second_user",
                    email: "second@example.com",
                    password: "PaSSw0rd_yo000",
                    password_confirmation: "PaSSw0rd_yo000" } }

        second_user = User.find_by(email: "second@example.com")
        expect(second_user).not_to be_creator
        expect(second_user).not_to be_super_admin
        expect(second_user).not_to be_trusted
        expect(Settings::General.mascot_user_id).to be_nil
      end

      it "creates creator and mascot users, grants roles, logs in, redirects, and enqueues Discover::RegisterWorker",
         :aggregate_failures do
        expect(Settings::General.mascot_user_id).to be_nil
        user_email = "yoooo#{rand(100)}@yo.co"

        sidekiq_assert_enqueued_with(job: Discover::RegisterWorker) do
          post "/users", params:
            { user: { name: "test #{rand(10)}",
                      username: "haha_#{rand(10)}",
                      email: user_email,
                      password: "PaSSw0rd_yo000",
                      password_confirmation: "PaSSw0rd_yo000" } }
        end

        expect(User.all.size).to be 2
        new_user = User.first
        expect(new_user.email).to eq user_email
        expect(new_user.registered).to be true
        expect(new_user.registered_at).not_to be_nil
        expect(new_user.super_admin?).to be true
        expect(new_user.trusted?).to be true
        expect(new_user.creator?).to be true
        expect(new_user.limited?).to be false
        expect(controller.current_user).to eq(new_user)
        expect(response).to redirect_to(new_admin_creator_setting_path)

        expect(Settings::General.mascot_user_id).to eq User.last.id
        mascot_account = User.mascot_account
        expect(mascot_account.username).to eq Users::CreateMascotAccount::MASCOT_PARAMS[:username]
        expect(mascot_account.email).to eq Users::CreateMascotAccount::MASCOT_PARAMS[:email]
      end

      it "creates super admin with valid params in FOREM_OWNER_SECRET scenario" do
        ENV["FOREM_OWNER_SECRET"] = "test"
        post "/users", params:
          { user: { name: "test #{rand(10)}",
                    username: "haha_#{rand(10)}",
                    email: "yoooo#{rand(100)}@yo.co",
                    password: "PaSSw0rd_yo000",
                    forem_owner_secret: "test",
                    password_confirmation: "PaSSw0rd_yo000" } }
        expect(User.first.super_admin?).to be true
      end

      it "does not authorize request in FOREM_OWNER_SECRET scenario if not passed correct value" do
        ENV["FOREM_OWNER_SECRET"] = "test"
        expect do
          post "/users", params:
            { user: { name: "test #{rand(10)}",
                      username: "haha_#{rand(10)}",
                      email: "yoooo#{rand(100)}@yo.co",
                      password: "PaSSw0rd_yo000",
                      forem_owner_secret: "not_test",
                      password_confirmation: "PaSSw0rd_yo000" } }
          expect(User.first).to be_nil
        end.to raise_error Pundit::NotAuthorizedError
      end
    end
  end
end
# rubocop:enable RSpec/AnyInstance
