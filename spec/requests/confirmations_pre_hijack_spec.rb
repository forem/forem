require "rails_helper"

RSpec.describe "Email confirmation pre-hijack protection", type: :request do
  let(:attacker_password) { "attacker-password-123" }

  before do
    allow(ForemStatsClient).to receive(:increment)
    allow(Rails.error).to receive(:report)
  end

  def issue_confirmation_token(user)
    raw_token, encrypted_token = Devise.token_generator.generate(User, :confirmation_token)
    user.update_columns(confirmation_token: encrypted_token, confirmation_sent_at: Time.current)
    raw_token
  end

  it "replaces pre-registered credentials when the confirmation link opens in another session",
     :aggregate_failures do
    email = "victim-#{SecureRandom.hex(4)}@example.com"
    attacker_account = create(
      :user,
      email: email,
      password: attacker_password,
      password_confirmation: attacker_password,
      confirmed_at: nil,
      registered: true,
      registered_at: Time.current,
    )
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
    token = issue_confirmation_token(attacker_account)

    get user_confirmation_path(confirmation_token: token)

    expect(response).to have_http_status(:found)
    expect(response.location).to include("/users/password/edit?reset_password_token=")
    expect(flash[:global_notice]).to eq(I18n.t("confirmations_controller.set_password"))
    expect(controller.current_user).to eq(attacker_account)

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
    expect(attacker_account.remember_token).to be_nil
    expect(attacker_account.remember_created_at).to be_nil
    expect(attacker_account.remember_me?("stale-remember-token", Time.current)).to be(false)
    expect(Authentication::AuthToken.valid_for_user?(old_jwt_payload, attacker_account)).to be(false)
  end

  it "keeps the chosen password when registration and confirmation use the same browser",
     :aggregate_failures do
    allow(Settings::Authentication).to receive(:allow_email_password_registration).and_return(true)
    allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
    allow_any_instance_of(ProfileImageUploader).to receive(:download!) # rubocop:disable RSpec/AnyInstance

    suffix = SecureRandom.hex(4)
    email = "confirm-#{suffix}@example.com"
    password = "Passw0rd!"
    post "/users", params: {
      user: {
        name: "Confirm User",
        username: "confirm_#{suffix}",
        email: email,
        password: password,
        password_confirmation: password
      }
    }
    user = User.find_by!(email: email)
    expect(user.confirmed?).to be(false)
    expect(session[ConfirmationsController::PENDING_CONFIRMATION_SESSION_KEY]).to eq(user.id)
    token = issue_confirmation_token(user)

    get user_confirmation_path(confirmation_token: token)

    expect(response).to redirect_to(root_path)
    expect(controller.current_user).to eq(user)
    expect(session[ConfirmationsController::PENDING_CONFIRMATION_SESSION_KEY]).to be_nil
    expect(user.reload.confirmed?).to be(true)
    expect(user.valid_password?(password)).to be(true)
    expect(flash[:global_notice]).to be_nil
  end
end
