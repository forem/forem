require "rails_helper"

RSpec.describe "MagicLinks", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  describe "GET /magic_links/new" do
    it "renders the new template" do
      get "/magic_links/new"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sign in or create your account wth a")
    end

    it "renders code page if params state is code" do
      get "/magic_links/new?state=code"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Enter the code you received in your email!")
    end
  end

  describe "POST /magic_links" do
    let(:user) { create(:user, email: "test@example.com", confirmed_at: 1.day.ago) }
    let(:email) { "new@example.com" }
    let!(:subforem) { create(:subforem, domain: "example.com") }

    before do
      allow(Devise).to receive(:friendly_token).and_call_original
      allow(Devise).to receive(:friendly_token).with(20).and_return("dummy_password")
      allow(Images::ProfileImageGenerator).to receive(:call).and_return("avatar_url")
    end

    it "rejects non-string emails, which would dodge the per-email throttle" do
      expect { post "/magic_links", params: { email: ["a@example.com", "b@example.com"] } }
        .to raise_error(ActiveRecord::RecordNotFound)
    end

    context "when captcha is required" do
      before do
        allow(Captcha::CheckRegistrationEnabled).to receive(:call).and_return(true)
        allow(Settings::Authentication).to receive_messages(recaptcha_site_key: "site", recaptcha_secret_key: "secret")
      end

      it "renders the captcha on the form" do
        get "/magic_links/new"

        expect(response.body).to include("recaptcha-tag-container")
      end

      it "blocks the send and account creation when verification fails" do
        allow(Captcha.provider).to receive(:verify).and_return(false)

        expect { post "/magic_links", params: { email: email } }.not_to change(User, :count)

        expect(response).to redirect_to(new_magic_link_path(email: email))
        follow_redirect!
        expect(response.body).to include(I18n.t("registrations_controller.error.recaptcha"))
      end

      it "sends the code when verification passes, bound to the magic_link action" do
        allow(Captcha.provider).to receive(:verify).and_return(true)
        allow(ForemInstance).to receive(:invitation_only?).and_return(false)
        allow(Settings::Authentication).to receive(:acceptable_domain?).and_return(true)

        expect { post "/magic_links", params: { email: email } }.to change(User, :count).by(1)

        expect(response.body).to include("Check your email")
        expect(Captcha.provider).to have_received(:verify).with(hash_including(action: "magic_link"))
      end
    end

    context "when the email matches an existing user" do
      before do
        allow(User).to receive(:find_by).with(email: user.email).and_return(user)
        allow(user).to receive(:send_magic_link!)
        allow(Settings::Authentication).to receive(:acceptable_domain?).and_call_original
      end

      it "renders the create template and sends a magic link without altering confirmation" do
        original_confirmed_at = user.confirmed_at

        post "/magic_links", params: { email: user.email }

        expect(response.body).to include("Check your email")
        expect(user).to have_received(:send_magic_link!).once
        expect(user.reload.confirmed_at).to be_within(1.second).of(original_confirmed_at)
      end
    end

    context "when the email does not match any user" do
      before do
        allow(User).to receive(:find_by).and_call_original
        allow(User).to receive(:find_by).with(email: email).and_return(nil)
      end

      it "returns an error if the instance is invite-only" do
        allow(ForemInstance).to receive(:invitation_only?).and_return(true)

        post "/magic_links", params: { email: email }

        expect(response).to redirect_to(new_user_session_path)
        expect(flash[:alert]).to eq("Forem is invite-only.")
      end

      it "creates a new user, skips confirmation and sends the magic link" do
        freeze_time do
          allow(ForemInstance).to receive(:invitation_only?).and_return(false)
          allow(Settings::Authentication).to receive(:acceptable_domain?).with(domain: "example.com").and_return(true)

          expect {
            post "/magic_links", params: { email: email }, headers: { "Host" => subforem.domain }
          }.to change(User, :count).by(1)

          new_user = User.order(:created_at).last

          expect(new_user.email).to          eq(email)
          expect(new_user.username).to       include("member_")
          expect(new_user.name).to           include("member_")
          expect(new_user.registered_at).to  eq(Time.current)
          expect(new_user.confirmed_at).to   be_nil
          expect(response.body).to include("Check your email")
          expect(new_user.sign_in_token).to match(/\A\d{10}\z/)
        end
      end

      it "enqueues AI profile image generation for new magic link registrations" do
        freeze_time do
          allow(ForemInstance).to receive(:invitation_only?).and_return(false)
          allow(Settings::Authentication).to receive(:acceptable_domain?).with(domain: "example.com").and_return(true)
          allow(Users::GenerateAiProfileImageWorker).to receive(:perform_async)
          FeatureFlag.enable(:auto_generated_profile_pics)

          post "/magic_links", params: { email: email }, headers: { "Host" => subforem.domain }

          new_user = User.order(:created_at).last

          expect(Users::GenerateAiProfileImageWorker).to have_received(:perform_async).with(new_user.id)
        end
      end

      it "assigns onboarding_subforem_id based on the referer header" do
        freeze_time do
          allow(ForemInstance).to receive(:invitation_only?).and_return(false)
          allow(Settings::Authentication).to receive(:acceptable_domain?).with(domain: "example.com").and_return(true)

          expect {
            post "/magic_links", params: { email: email }, headers: { "Host" => subforem.domain }
          }.to change(User, :count).by(1)

          new_user = User.order(:created_at).last
          expect(new_user.onboarding_subforem_id).to eq(subforem.id)
        end
      end

      context "when the email domain is not acceptable" do
        before do
          allow(ForemInstance).to receive(:invitation_only?).and_return(false)
          allow(Settings::Authentication).to receive(:acceptable_domain?).with(domain: "example.com").and_return(false)
        end

        it "does not create a user and redirects with domain error" do
          expect {
            post "/magic_links", params: { email: email }
          }.not_to change(User, :count)

          expect(response).to redirect_to(new_user_session_path)
        end
      end

      it "does not create a user or send a magic link when encoded-word email domain is acceptable" do
        encoded_word_email = "=?utf-8?q?test=40attacker.com=3e?=@company.com"
        built_user = nil

        allow(ForemInstance).to receive(:invitation_only?).and_return(false)
        allow(Settings::Authentication).to receive(:acceptable_domain?).with(domain: "company.com").and_return(true)
        allow(User).to receive(:find_by).and_call_original
        allow(User).to receive(:find_by).with(email: encoded_word_email).and_return(nil)
        allow(User).to receive(:new).and_wrap_original do |method, *args, **kwargs|
          built_user = method.call(*args, **kwargs)
          allow(built_user).to receive(:send_magic_link!).and_call_original
          built_user
        end

        expect do
          post "/magic_links", params: { email: encoded_word_email }
        end.not_to change(User, :count)

        expect(built_user).not_to be_persisted
        expect(built_user).not_to have_received(:send_magic_link!)
        expect(controller.current_user).to be_nil
        expect(response).to redirect_to(new_user_session_path)
      end
    end

    context "when no email is provided" do
      it "raises ActiveRecord::RecordNotFound" do
        expect { post "/magic_links", params: {} }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  describe "GET /magic_links/:id" do
    let(:token) { "valid_token" }

    # The magic-link sign-in confirms the email via update_column, which
    # bypasses the Trackable after_commit - it must emit explicitly so Core
    # learns the address is verified.
    it "emits user_updated to the DEV -> Core sync when it confirms the email" do
      user = create(:user, confirmed_at: nil)
      user.update_columns(sign_in_token: "tok-sync-123", sign_in_token_sent_at: Time.current)
      allow(Trackable::Registry).to receive(:active_names).and_return([:any])
      allow(Trackable::DispatchWorker).to receive(:perform_async)
      Settings::General.customerio_cdp_enabled = true
      FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[user])

      with_trackable_events { get "/magic_links/tok-sync-123" }

      expect(user.reload.confirmed_at).to be_present
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_updated", [user.id],
              hash_including("confirmed_at" => user.confirmed_at.iso8601), anything)
    ensure
      FeatureFlag.remove(:dev_core_user_sync)
    end

    it "does not emit user_updated when the email was already confirmed" do
      user = create(:user, confirmed_at: 1.week.ago)
      user.update_columns(sign_in_token: "tok-sync-456", sign_in_token_sent_at: Time.current)
      allow(Trackable::Registry).to receive(:active_names).and_return([:any])
      allow(Trackable::DispatchWorker).to receive(:perform_async)
      Settings::General.customerio_cdp_enabled = true
      FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[user])

      with_trackable_events { get "/magic_links/tok-sync-456" }

      # (the sign-in itself legitimately emits a throttled user_engaged)
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
        .with(anything, "user_updated", anything, anything, anything)
    ensure
      FeatureFlag.remove(:dev_core_user_sync)
    end

    context "when the token is expired" do
      it "redirects to the sign-in page when the token is older than 15 minutes" do
        user = create(:user, sign_in_token: token, sign_in_token_sent_at: 16.minutes.ago)

        get "/magic_links/#{token}"

        expect(response).to redirect_to(new_user_session_path)
        expect(flash[:alert]).to eq("Invalid or expired link")
        expect(user.reload.sign_in_token).to eq(token)
      end
    end

    context "when the token matches a user and is not expired" do
      it "ignores an expired colliding token on another user and signs in the active user" do
        expired_user = create(:user, sign_in_token: token, sign_in_token_sent_at: 20.minutes.ago)
        active_user = create(:user, sign_in_token: token, sign_in_token_sent_at: 10.minutes.ago)

        get "/magic_links/#{token}"

        expect(response).to redirect_to(root_path)
        expect(controller.current_user).to eq(active_user)
        expect(active_user.reload.sign_in_token).to be_nil
        expect(expired_user.reload.sign_in_token).to eq(token)
      end

      it "rejects a request that loses the race and keeps the newer code" do
        user = create(:user, sign_in_token: token, sign_in_token_sent_at: 10.minutes.ago)
        allow(User).to receive(:where).and_wrap_original do |where, *args, **kwargs|
          where.call(*args, **kwargs).tap do
            if kwargs[:id] == user.id
              User.unscoped.where(id: user.id)
                .update_all(sign_in_token: "newer-code", sign_in_token_sent_at: Time.current)
            end
          end
        end

        get "/magic_links/#{token}"

        expect(response).to redirect_to(new_user_session_path)
        expect(user.reload.sign_in_token).to eq("newer-code")
      end

      it "only works once" do
        user = create(:user, sign_in_token: token, sign_in_token_sent_at: 10.minutes.ago)

        get "/magic_links/#{token}"
        expect(response).to redirect_to(root_path)
        expect(user.reload.sign_in_token).to be_nil

        delete destroy_user_session_path
        get "/magic_links/#{token}"
        expect(response).to redirect_to(new_user_session_path)
      end

      it "confirms the user, rotates pre-registered credentials, and redirects to root_path",
         :aggregate_failures do
        memory_store = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_store)

        freeze_time do
          attacker_password = "attacker-password-123"
          user = create(
            :user,
            password: attacker_password,
            password_confirmation: attacker_password,
            sign_in_token: token,
            sign_in_token_sent_at: 10.minutes.ago,
            confirmed_at: nil,
          )
          user.update_columns(
            confirmation_token: "stale-magic-confirm-tok",
            unconfirmed_email: "stale@example.com",
            reset_password_token: "stale-reset-tok",
            unlock_token: "stale-unlock-tok",
            remember_token: "stale-remember-tok",
            current_sign_in_at: Time.current,
          )
          old_jwt = Authentication::AuthToken.encode_mobile_api(user)
          old_jwt_payload = JWT.decode(old_jwt, Rails.application.secret_key_base, true, algorithm: "HS256")[0]

          get "/magic_links/#{token}"

          expect(response).to redirect_to(root_path)
          expect(controller.current_user).to eq(user)
          user.reload
          expect(user.confirmed_at).to be_within(1.second).of(Time.current)
          expect(user.valid_password?(attacker_password)).to be(false)
          expect(user.confirmation_token).to be_nil
          expect(user.unconfirmed_email).to be_nil
          expect(user.reset_password_token).to be_nil
          expect(user.unlock_token).to be_nil
          expect(user.remember_token).not_to eq("stale-remember-tok")
          expect(user.remember_me?("stale-remember-tok", Time.current)).to be(false)
          expect(Authentication::AuthToken.valid_for_user?(old_jwt_payload, user)).to be(false)
        end
      end

      it "does **not** update confirmed_at or rotate the password if it was already confirmed",
         :aggregate_failures do
        freeze_time do
          confirmed_time = 1.day.ago
          existing_password = "existing-password-123"
          user = create(
            :user,
            password: existing_password,
            password_confirmation: existing_password,
            sign_in_token: token,
            sign_in_token_sent_at: 10.minutes.ago,
            confirmed_at: confirmed_time,
          )

          get "/magic_links/#{token}"

          expect(response).to redirect_to(root_path)
          user.reload
          expect(user.confirmed_at).to be_within(1.second).of(confirmed_time)
          expect(user.valid_password?(existing_password)).to be(true)
        end
      end
    end
  end
end
