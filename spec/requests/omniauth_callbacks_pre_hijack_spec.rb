require "rails_helper"

RSpec.describe "OAuth pre-hijack protection" do
  include OmniauthHelpers
  include OmniauthSessionHelpers

  let(:shared_email) { "victim@example.com" }
  let(:attacker_password) { "attacker-password-123" }

  before do
    allow(ForemStatsClient).to receive(:increment)
    allow(Rails.error).to receive(:report)
    allow(Settings::Authentication).to receive_messages(
      providers: Authentication::Providers.available,
      acceptable_domain?: true,
    )
  end

  after { omniauth_reset_mock }

  def github_payload(uid:, email:, nickname: "victim_gh")
    OmniAuth::AuthHash.new(
      provider: "github",
      uid: uid,
      info: OmniAuth::AuthHash::InfoHash.new(
        email: email,
        name: "Victim User",
        nickname: nickname,
        image: "https://dummyimage.com/400x400.jpg",
      ),
      credentials: OmniAuth::AuthHash.new(token: "github-access-token", secret: "sec"),
      extra: { raw_info: { name: "Victim User", created_at: 2.years.ago.iso8601 } },
    )
  end

  it "prevents an attacker from taking over a pre-registered unconfirmed account after OAuth sign-in",
     :aggregate_failures do
    attacker_account = create(
      :user,
      email: shared_email,
      password: attacker_password,
      password_confirmation: attacker_password,
      confirmed_at: nil,
      registered: true,
      registered_at: Time.current,
    )
    old_confirmation_token = "prehijack-confirm-token"
    attacker_account.update_columns(
      confirmation_token: old_confirmation_token,
      confirmation_sent_at: 10.minutes.ago,
    )

    omniauth_sign_in(:github, github_payload(uid: "gh-victim-9001", email: shared_email))

    expect(response).to have_http_status(:found)
    expect(response.location).not_to include("/confirm-email")
    expect(signed_in_user_id).to eq(attacker_account.id)

    attacker_account.reload
    expect(attacker_account.confirmed?).to be(true)
    expect(attacker_account.valid_password?(attacker_password)).to be(false)
    expect(attacker_account.confirmation_token).to be_nil

    # Sign out the victim session to simulate the attacker attempting login
    delete destroy_user_session_path

    # Attacker's password sign-in is rejected
    post user_session_path, params: { user: { email: shared_email, password: attacker_password } }
    expect(controller.current_user).to be_nil

    # Stale confirmation link is rejected and does not sign in the attacker
    get user_confirmation_path(confirmation_token: old_confirmation_token)
    expect(response.body).to include("Confirmation token is invalid")
    expect(controller.current_user).to be_nil
  end
end
