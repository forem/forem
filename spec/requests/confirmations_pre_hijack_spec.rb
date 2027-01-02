require "rails_helper"

RSpec.describe "Email confirmation pre-hijack protection", type: :request do
  let(:attacker_password) { "attacker-password-123" }

  before do
    allow(ForemStatsClient).to receive(:increment)
    allow(Rails.error).to receive(:report)
    allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
    allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
    allow_any_instance_of(ProfileImageUploader).to receive(:download!) # rubocop:disable RSpec/AnyInstance
  end

  def register_unconfirmed_user(http_session, email:, password:)
    http_session.post "/users", params: {
      user: {
        name: "Confirm User",
        username: "confirm_#{SecureRandom.hex(4)}",
        email: email,
        password: password,
        password_confirmation: password
      }
    }
    User.find_by!(email: email)
  end

  it "replaces pre-registered credentials when the confirmation link opens in another session",
     :aggregate_failures do
    email = "victim-#{SecureRandom.hex(4)}@example.com"
    attacker_session = open_session
    attacker_account = register_unconfirmed_user(attacker_session, email: email, password: attacker_password)
    expect(attacker_account.confirmed?).to be(false)

    attacker_account.update_columns(
      reset_password_token: "stale-reset-token",
      reset_password_sent_at: 1.hour.ago,
      sign_in_token: "stale-sign-in-token",
      sign_in_token_sent_at: 5.minutes.ago,
      unlock_token: "stale-unlock-token",
      remember_token: "stale-remember-token",
      remember_created_at: 1.hour.ago,
    )
    old_jwt = Authentication::AuthToken.encode_mobile_api(attacker_account)
    old_jwt_payload = JWT.decode(old_jwt, Rails.application.secret_key_base, true, algorithm: "HS256")[0]
    token = attacker_account.confirmation_token
    expect(token).to be_present

    victim_session = open_session
    victim_session.get user_confirmation_path(confirmation_token: token)

    expect(victim_session.response).to have_http_status(:found)
    expect(victim_session.response.location).to include("/users/password/edit?reset_password_token=")
    expect(victim_session.flash[:global_notice]).to eq(I18n.t("confirmations_controller.set_password"))
    expect(victim_session.controller.current_user).to eq(attacker_account)
    pending_key = ConfirmationsController::PENDING_CONFIRMATION_SESSION_KEY
    expect(attacker_session.session[pending_key]).to eq(attacker_account.id)
    expect(victim_session.session[pending_key]).to be_nil

    attacker_account.reload
    expect(attacker_account.confirmed?).to be(true)
    expect(attacker_account.email).to eq(email)
    expect(attacker_account.valid_password?(attacker_password)).to be(false)
    expect(attacker_account.confirmation_token).to be_nil
    expect(attacker_account.confirmation_sent_at).to be_nil
    expect(attacker_account.unconfirmed_email).to be_nil
    expect(attacker_account.reset_password_token).to be_present
    expect(attacker_account.reset_password_sent_at).to be_present
    expect(attacker_account.sign_in_token).to be_nil
    expect(attacker_account.sign_in_token_sent_at).to be_nil
    expect(attacker_account.unlock_token).to be_nil
    expect(attacker_account.remember_token).not_to eq("stale-remember-token")
    expect(attacker_account.remember_created_at).to be > 1.hour.ago
    expect(attacker_account.remember_me?("stale-remember-token", Time.current)).to be(false)
    expect(Authentication::AuthToken.valid_for_user?(old_jwt_payload, attacker_account)).to be(false)
  end

  it "keeps the chosen password when registration and confirmation use the same browser",
     :aggregate_failures do
    suffix = SecureRandom.hex(4)
    email = "confirm-#{suffix}@example.com"
    password = "Passw0rd!"
    user = register_unconfirmed_user(self, email: email, password: password)
    expect(user.confirmed?).to be(false)
    expect(session[ConfirmationsController::PENDING_CONFIRMATION_SESSION_KEY]).to eq(user.id)
    token = user.confirmation_token
    expect(token).to be_present

    get user_confirmation_path(confirmation_token: token)

    expect(response).to redirect_to(root_path)
    expect(controller.current_user).to eq(user)
    expect(session[ConfirmationsController::PENDING_CONFIRMATION_SESSION_KEY]).to be_nil
    expect(user.reload.confirmed?).to be(true)
    expect(user.valid_password?(password)).to be(true)
    expect(flash[:global_notice]).to be_nil
  end
end
