require "rails_helper"

RSpec.describe "UserSettings" do
  let(:user) { create(:user, profile_image: nil) }

  describe "GET /settings/:tab" do
    context "when not signed-in" do
      it "redirects them to login" do
        get "/settings"
        expect(response).to redirect_to("/enter")
      end

      it "ignores malformed X-Forwarded-Host headers when redirecting" do
        get "/settings", headers: { "X-Forwarded-Host" => "/efx" }

        expect(response).to redirect_to("/enter")
        expect(response.location).to eq("http://www.example.com/enter")
      end
    end

    context "when signed-in" do
      before { sign_in user }

      it "renders all settings tabs with their expected content", :aggregate_failures do
        user_with_image = create(:user)
        profile_field = create(:profile_field)
        sign_in user_with_image

        (Constants::Settings::TAB_LIST + ["Billing"]).each do |tab|
          tab_slug = tab.downcase.tr(" ", "-")
          get user_settings_path(tab_slug)

          expect(response).to have_http_status(:ok)
          expect(response.body).to include("@#{user_with_image.username}") unless tab == "Organization"

          case tab_slug
          when "profile"
            expect(response.body).to include("User", "user[profile_image]", "user[remove_profile_image]",
                                             profile_field.profile_field_group.name)
            html = Nokogiri::HTML(response.body)
            checkbox = html.at_css('input[type="checkbox"][id="user[remove_profile_image]"]')
            expect(checkbox["aria-describedby"]).to eq("remove-profile-image-description")
            expect(html.css('label[for="user[remove_profile_image]"] p')).to be_empty
            expect(html.css("p#remove-profile-image-description.crayons-field__description")).to be_present
          when "customization"
            expect(response.body).to include(
              "Appearance", "Writing", "Content", "Sponsors", "Announcements", "Content Relocation",
              "theme-selector--system-theme", "theme-selector--light-theme", "theme-selector--dark-theme",
              "function applyColorMode", "prefers-color-scheme: dark",
              "disallow_subforem_reassignment", "Disable automatic relocation of my content to other subforems"
            )
          when "notifications"
            expect(response.body).to include("Email notifications", "Mobile notifications", "General notifications")
          when "account"
            expect(response.body).to include("Set new password", "Account emails", "Danger Zone")
          when "billing"
            expect(response.body).to include("Billing")
          when "organization"
            expect(response.body).to include("Join An Organization", "Create An Organization")
          when "extensions"
            expect(response.body).to include("Comment templates", "API Keys", "Manage my RSS feeds")
            expect(response.body).not_to include("github-repos-container")
            html = Nokogiri::HTML(response.body)
            desc = html.at_css("p#api-key-description.crayons-field__description")
            expect(desc).to be_present
            expect(desc.text.strip).to eq(I18n.t("views.settings.extensions.api.gen.text"))

            input = html.at_css('input#api_secret_description[name="api_secret[description]"]')
            expect(input["aria-describedby"]).to eq("api-key-description")

            button = html.at_css('form[action="/users/api_secrets"] button[type="submit"]')
            expect(button[:class].split).to include("crayons-btn", "crayons-btn--secondary")
            expect(button[:class].split).not_to include("crayon-btn--secondary")
          end
        end
      end

      it "handles unknown tabs, missing profile image, previous registration, trusted notifications, and templates",
         :aggregate_failures do
        expect { get "/settings/does-not-exist" }.to raise_error(ActiveRecord::RecordNotFound)

        get "/settings?state=previous-registration"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("user[profile_image]",
                                         "There is an existing account authorized with that social account")
        expect(response.body).not_to include("user[remove_profile_image]")

        user.add_role(:trusted)
        get user_settings_path(:notifications)
        expect(response.body).to include("Moderator notifications")

        response_template = create(:response_template, user: user)
        get user_settings_path(tab: "response-templates", id: response_template.id)
        expect(response.body).to include("Edit comment template")
      end

      it "does not render admin email templates for a non-admin moderator", :aggregate_failures do
        moderator = create(:user, :tag_moderator)
        own_template = create(:response_template, user: moderator, title: "Mod personal", content: "Personal body")
        admin_template = create(
          :response_template,
          user: nil,
          type_of: "email_reply",
          content_type: "html",
          title: "Admin email title",
          content: "Admin email body",
        )
        sign_in moderator

        get user_settings_path(tab: "response-templates", id: admin_template.id)
        expect(response.body).not_to include(admin_template.title, admin_template.content)
        expect(response.body).to include(own_template.title)

        get user_settings_path(tab: "response-templates", id: own_template.id)
        expect(response.body).to include("Edit comment template", own_template.title, own_template.content)
      end
    end

    describe ":account" do
      let(:remove_oauth_section) { "Remove OAuth Associations" }
      let(:remove_oauth_description) { "You can remove one of your authentication methods" }
      let(:remove_oauth_instructions) { "Please add another authentication method" }
      let(:user) do
        create(:user, :without_profile, :with_identity, profile_image: nil,
                                                        identities: Authentication::Providers.available.first(2))
      end

      before do
        omniauth_mock_providers_payload
        sign_in user
      end

      it "renders Remove OAuth Associations states based on enabled identities", :aggregate_failures do
        allow(Authentication::Providers).to receive(:enabled).and_return(Authentication::Providers.available)

        get user_settings_path(tab: "account")
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(remove_oauth_description)
        expect(response.body).not_to include(remove_oauth_instructions)

        provider = Authentication::Providers.available.first
        allow(Authentication::Providers).to receive(:enabled).and_return([provider])
        user.association(:identities_enabled).reset

        get user_settings_path(tab: "account")
        expect(response.body).not_to include(remove_oauth_description)
        expect(response.body).to include(remove_oauth_instructions)

        allow(user).to receive(:identities).and_return(user.identities.where(provider: provider))
        user.association(:identities_enabled).reset

        get user_settings_path(tab: "account")
        expect(response.body).not_to include(remove_oauth_description)
        expect(response.body).to include(remove_oauth_instructions)

        allow(Authentication::Providers).to receive(:enabled).and_return([])
        user.association(:identities_enabled).reset

        get user_settings_path(tab: "account")
        expect(response.body).not_to include(remove_oauth_section)
      end
    end

    describe "connect providers accounts" do
      before do
        omniauth_mock_providers_payload
      end

      it "does not render the text for the enabled or disabled provider the user has an identity for",
         :aggregate_failures do
        allow(Authentication::Providers).to receive(:enabled).and_return(Authentication::Providers.available)
        user = create(:user, :with_identity, profile_image: nil, identities: [:github])

        sign_in user
        get user_settings_path

        expect(response.body).not_to include("Connect GitHub Account")

        providers = Authentication::Providers.available - %i[github]
        allow(Authentication::Providers).to receive(:enabled).and_return(providers)
        user.association(:identities_enabled).reset

        get user_settings_path

        expect(response.body).not_to include("Connect GitHub Account")
      end

      it "renders connect text for enabled missing providers and excludes Apple", :aggregate_failures do
        allow(Authentication::Providers).to receive(:enabled).and_return(Authentication::Providers.available)
        user = create(:user, :with_identity, profile_image: nil, identities: [:twitter])

        sign_in user
        get user_settings_path

        expect(response.body).to include("Connect GitHub Account")
        expect(response.body).not_to include("Connect Apple Account")
      end

      # Identities created through the admin API carry nothing but a uid, so
      # they have no auth payload to read an email from.
      it "points a uid-only mlh identity at MLH, labels it MLH email, and offers relinking", :aggregate_failures do
        allow(Authentication::Providers).to receive(:enabled).and_return(Authentication::Providers.available)
        user = create(:user, :without_profile, profile_image: nil)
        Identity.create!(user: user, provider: "mlh", uid: "core-user-id")

        sign_in user
        get user_settings_path(tab: "account")

        expect(response.body).to include("https://www.mlh.com/account/profile", "Sign in to MLH", "MLH email",
                                         "Reconnect MLH Account")
        expect(response.body).not_to include("Please relink your", "MyMLH email", "my.mlh.io", "my.mlh.com")
      end

      it "links MLH profile settings and does not offer relink for an mlh identity with a payload",
         :aggregate_failures do
        allow(Authentication::Providers).to receive(:enabled).and_return(Authentication::Providers.available)
        user = create(:user, :without_profile, :with_identity, profile_image: nil, identities: %i[github mlh])

        sign_in user
        get user_settings_path(tab: "account")

        expect(response.body).to include('href="https://www.mlh.com/account/profile">MLH profile settings</a>')
        expect(response.body).not_to include("my.mlh.io/oauth/applications", "Reconnect MLH Account",
                                             "Connect MLH Account")
      end
    end

    describe "GitHub repositories" do
      it "renders the repositories container if the user has authenticated through GitHub" do
        omniauth_mock_providers_payload
        allow(Authentication::Providers).to receive(:enabled).and_return(Authentication::Providers.available)
        user = create(:user, :without_profile, :with_identity, profile_image: nil, identities: [:github])

        sign_in user
        get user_settings_path(:extensions)

        expect(response.body).to include("github-repos-container")
      end
    end
  end

  describe "PUT /update/:id" do
    before { sign_in user }

    it "updates profile, settings preferences, and returns validation errors on invalid inputs", :aggregate_failures do
      user.update_column(:profile_updated_at, 2.weeks.ago)
      put "/users/#{user.id}", params: { user: { tab: "profile", username: "new_username" } }
      expect(user.reload.profile_updated_at).to be > 2.minutes.ago

      expect(user.setting.display_announcements).to be(true)

      expect do
        put users_settings_path(user.setting.id), params: { users_setting: { display_announcements: 0 } }
      end.to change { user.setting.reload.display_announcements }.from(true).to(false)

      expect(user.setting.reload.display_announcements).to be(false)

      expect(user.setting.disallow_subforem_reassignment).to be(false)

      expect do
        put users_settings_path(user.setting.id), params: { users_setting: { disallow_subforem_reassignment: 1 } }
      end.to change { user.setting.reload.disallow_subforem_reassignment }.from(false).to(true)

      expect do
        put users_settings_path(user.setting.id), params: { users_setting: { disallow_subforem_reassignment: 0 } }
      end.to change { user.setting.reload.disallow_subforem_reassignment }.from(true).to(false)

      expect do
        put users_settings_path(user.setting.id), params: { users_setting: { config_theme: "system_theme" } }
      end.to change { user.setting.reload.config_theme }.from("light_theme").to("system_theme")

      expect do
        put users_settings_path(user.setting.id), params: { users_setting: { config_theme: "dark_theme" } }
      end.to change { user.setting.reload.config_theme }.from("system_theme").to("dark_theme")

      user.setting.update!(disallow_subforem_reassignment: true)
      get user_settings_path(:customization)
      expect(response.body).to include('checked="checked"')

      put "/users/#{user.id}", params: { user: { tab: "profile", username: "h" } }
      expect(response.body).to include("Username is too short")

      put "/users/#{user.id}", params: { user: { password: "1", password_confirmation: "1" } }
      expect(flash[:error]).to include("Password is too short")

      put "/users/#{user.id}", params: { user: { password: "asdfghjk", password_confirmation: "qwertyui" } }
      expect(flash[:error]).to include("Password doesn't match password confirmation")
    end

    context "when changing the account email with Customer.io delivery on" do
      let(:new_email) { "changed-#{SecureRandom.hex(4)}@example.com" }

      let(:api_client) { instance_double(Customerio::APIClient, send_email: { "delivery_id" => "x" }) }

      before do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_APP_KEY").and_return("app-key")
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
        stub_const("CUSTOMERIO_API", api_client)
      end

      after { FeatureFlag.remove(Deliverable::CUSTOMERIO_FLAG) }

      it "hands the verification mail to Customer.io for the new address instead of holding it", :aggregate_failures do
        perform_enqueued_jobs do
          put "/users/#{user.id}", params: { user: { tab: "account", email: new_email } }
        end

        expect(user.reload.unconfirmed_email).to eq(new_email)
        expect(flash[:settings_notice]).to be_present
        expect(api_client).to have_received(:send_email).once.with(
          satisfy do |request|
            request.message[:to] == new_email &&
              request.message[:identifiers] == { email: new_email } &&
              request.message[:disable_message_retention] == true
          end,
        )
      end
    end

    context "when requesting an export of the articles" do
      def send_request(export_requested: true, export_include_images: nil)
        user_params = { tab: :account, export_requested: export_requested }
        user_params[:export_include_images] = export_include_images unless export_include_images.nil?
        put user_path(user.id), params: { user: user_params }
      end

      it "renders an unchecked optional checkbox to include post images on the account settings page",
         :aggregate_failures do
        get user_settings_path(:account)

        expect(response).to have_http_status(:ok)
        checkbox = Nokogiri::HTML(response.body).at_css('input#user_export_include_images[type="checkbox"]')
        expect(checkbox).to be_present
        expect(checkbox["name"]).to eq("user[export_include_images]")
        expect(checkbox["checked"]).to be_nil
      end

      it "updates export_requested, sets flash, updates the account page, and sends an email", :aggregate_failures do
        allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)

        send_request
        expect(user.reload.export_requested).to be(true)
        expect(flash[:settings_notice]).to include("The export will be emailed to you shortly.")

        follow_redirect!
        expect(response.body).not_to include("Request an export of your posts")
        expect(response.body).to include("You have recently requested an export")

        expect do
          sidekiq_perform_enqueued_jobs(only: ExportContentWorker)
        end.to change { ActionMailer::Base.deliveries.count }.by(1)
      end

      it "enqueues ExportContentWorker without images by default and with images when opted in",
         :aggregate_failures do
        allow(ExportContentWorker).to receive(:perform_async)

        send_request(export_requested: true)
        expect(ExportContentWorker).to have_received(:perform_async).with(user.id, user.email).once

        user.update!(export_requested: false)
        send_request(export_requested: true, export_include_images: "1")
        expect(ExportContentWorker).to have_received(:perform_async).with(user.id, user.email, true).once
      end

      it "does not send an email if there was no request" do
        sidekiq_perform_enqueued_jobs(only: ExportContentWorker) do
          expect { send_request(export_requested: false, export_include_images: "1") }
            .not_to(change { ActionMailer::Base.deliveries.count })
        end
      end
    end

    context "when requesting a fetch of the feed", vcr: { cassette_name: "feeds_import_medium_vaidehi" } do
      let(:feed_url) { "https://medium.com/feed/@vaidehijoshi" }
      let(:user) do
        u = create(:user, :without_profile, profile_image: nil)
        u.setting.update(feed_url: feed_url)
        u
      end

      it "invokes Feeds::ImportArticlesWorker" do
        allow(Feeds::ImportArticlesWorker).to receive(:perform_async).with(user.id)

        put users_settings_path(user.setting.id), params: { users_setting: { feed_url: feed_url } }

        expect(Feeds::ImportArticlesWorker).to have_received(:perform_async).with(user.id)
      end
    end
  end

  describe "DELETE /users/remove_identity" do
    let(:provider) { Authentication::Providers.available.first }

    context "when user has multiple identities" do
      let(:user) do
        identities = Authentication::Providers.available.first(2) | %i[github twitter]
        create(:user, :without_profile, :with_identity, profile_image: nil, identities: identities)
      end

      before do
        omniauth_mock_providers_payload
        allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)
        sign_in user
      end

      it "removes the identity, clears username, updates timestamp, and redirects with notice", :aggregate_failures do
        original_profile_updated_at = user.profile_updated_at
        auth_provider = Authentication::Providers.get!(provider)

        expect do
          delete users_remove_identity_path, params: { provider: provider }
        end.to change(user.identities, :count).by(-1)

        expect(user.identities.map(&:provider)).not_to include(provider)
        expect(user.public_send(:"#{provider}_username")).to be_nil
        expect(user.profile_updated_at.to_i).to be > original_profile_updated_at.to_i
        expect(response).to redirect_to("/settings/account")
        expect(flash[:settings_notice]).to eq("Your #{auth_provider.official_name} account was successfully removed.")
      end

      it "redirects the user with an error if the corresponding provider has been since disabled" do
        providers = Authentication::Providers.available - [provider]
        allow(Authentication::Providers).to receive(:enabled).and_return(providers)
        delete users_remove_identity_path, params: { provider: provider }
        expect(response).to redirect_to("/settings/account")

        error =
          "An error occurred. Please try again or send an email to: #{ForemInstance.contact_email}"
        expect(flash[:error]).to eq(error)
      end

      it "does not show the 'Remove OAuth' section afterwards if only one identity remains" do
        providers = Authentication::Providers.available.first(2)
        allow(user).to receive(:identities).and_return(user.identities.where(provider: providers))

        delete users_remove_identity_path, params: { provider: providers.first }
        expect(response.body).not_to include("Remove OAuth Associations")
      end

      it "keeps GitHub repositories for non-GitHub removals and removes them when GitHub is removed",
         :aggregate_failures do
        repo = create(:github_repo, user: user)

        expect do
          delete users_remove_identity_path, params: { provider: :twitter }
        end.not_to change(user.github_repos, :count)

        expect do
          delete users_remove_identity_path, params: { provider: :github }
        end.to change(user.github_repos, :count).by(-1)

        expect(GithubRepo.exists?(id: repo.id)).to be(false)
      end
    end

    # Users won't be able to do this via the view, but in case they hit the route somehow...
    context "when user has only one identity" do
      let(:user) { create(:user, :without_profile, :with_identity, profile_image: nil, identities: [provider]) }

      before do
        omniauth_mock_providers_payload
        sign_in user
      end

      it "does not delete any identities and redirects with flash error", :aggregate_failures do
        expect do
          delete users_remove_identity_path, params: { provider: provider }
        end.not_to change(user.identities, :count)

        error =
          "An error occurred. Please try again or send an email to: #{ForemInstance.contact_email}"
        expect(flash[:error]).to eq(error)
        expect(response).to redirect_to(user_settings_path(:account))
      end
    end
  end

  describe "DELETE /users/email_change" do
    let(:pending_email) { "pending-#{SecureRandom.hex(4)}@example.com" }
    let(:confirmation_token) { Devise.friendly_token }

    def request_pending_change
      user.update_columns(
        unconfirmed_email: pending_email,
        confirmation_token: confirmation_token,
        confirmation_sent_at: Time.current,
      )
    end

    context "when signed out" do
      it "redirects to sign in" do
        delete cancel_email_change_path

        expect(response).to redirect_to("/enter")
      end
    end

    context "when signed in" do
      before { sign_in user }

      it "offers cancel on settings pages that show the pending-change notice" do
        request_pending_change

        get user_settings_path("notifications")

        expect(response.body).to include(I18n.t("views.settings.cancel_email_change"))
        expect(response.body).to include(pending_email)
        expect(response.body).to include("return confirm(")
      end

      it "clears the pending address and invalidates the emailed link without changing the current email",
         :aggregate_failures do
        request_pending_change
        original_email = user.email

        expect do
          delete cancel_email_change_path
        end.to change(Note, :count).by(1)

        user.reload
        expect(user.email).to eq(original_email)
        expect(user.unconfirmed_email).to be_nil
        expect(user.confirmation_token).to be_nil
        expect(user.confirmed_at).to be_present
        expect(response).to redirect_to(user_settings_path("profile"))
        expect(flash[:settings_notice]).to eq(I18n.t("users_controller.email_change_cancelled"))

        expect(user.notes.last.reason).to eq("email_change_cancelled")
        expect(user.notes.last.content).to include(pending_email)

        expect(User.confirm_by_token(confirmation_token).errors[:confirmation_token]).to be_present
        expect(user.reload.email).to eq(original_email)
      end

      it "does nothing when no email change is pending" do
        original_email = user.email

        expect do
          delete cancel_email_change_path
        end.not_to change(Note, :count)

        expect(user.reload.email).to eq(original_email)
        expect(flash[:settings_notice]).to eq(I18n.t("users_controller.no_pending_email_change"))
      end
    end
  end
end
