require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Authentication::Authenticator, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:current_user, refind: true) { create(:user, :without_profile) }
  let_it_be(:target, refind: true) { create(:user, :without_profile) }

  def mlh_payload(uid:, email:)
    OmniAuth::AuthHash.new(
      provider: "mlh",
      uid: uid,
      info: OmniAuth::AuthHash::InfoHash.new(email: email, name: "MLH User"),
      credentials: OmniAuth::AuthHash.new(token: "tok_#{uid}", secret: "sec"),
      extra: { raw_info: { created_at: 2.years.ago.iso8601 } },
    )
  end

  before do
    omniauth_mock_mlh_payload
    allow(ForemStatsClient).to receive(:increment)
    allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)
  end

  context "when a different user is signed in and the incoming identity resolves elsewhere" do
    it "raises AccountSwitchConfirmation carrying the resolved target (exact verified email)" do
      payload = mlh_payload(uid: "core-switch-1", email: target.email)

      expect do
        expect do
          described_class.call(payload, current_user: current_user)
        end.to raise_error(
          Authentication::Errors::AccountSwitchConfirmation,
        ) { |error| expect(error.target_user).to eq(target) }
      end.not_to change(Identity, :count)
    end

    it "raises AccountSwitchConfirmation carrying the resolved target (uid ownership)" do
      create(:identity, user: target, provider: "mlh", uid: "core-switch-2")
      payload = mlh_payload(uid: "core-switch-2", email: "nobody-else@example.com")

      expect do
        described_class.call(payload, current_user: current_user)
      end.to raise_error(
        Authentication::Errors::AccountSwitchConfirmation,
      ) { |error| expect(error.target_user).to eq(target) }
    end

    it "fails closed without attaching when the resolved account is suspended" do
      target.add_role(:suspended)
      payload = mlh_payload(uid: "core-switch-3", email: target.email)

      expect do
        expect do
          described_class.call(payload, current_user: current_user)
        end.to raise_error(Authentication::Errors::Ineligible)
      end.not_to change(Identity, :count)
    end
  end

  context "when the signed-in user resolves as the identity's owner themselves" do
    it "attaches normally without requiring confirmation" do
      payload = mlh_payload(uid: "core-self-1", email: current_user.email)

      expect(described_class.call(payload, current_user: current_user)).to eq(current_user)
      expect(current_user.identities.find_by(provider: "mlh").uid).to eq("core-self-1")
    end
  end

  context "when the incoming unclaimed identity resolves to nobody" do
    it "keeps the normal attach-to-current-user flow" do
      payload = mlh_payload(uid: "core-nobody-1", email: "unclaimed@example.com")

      expect do
        expect(described_class.call(payload, current_user: current_user)).to eq(current_user)
      end.to change(Identity, :count).by(1)
    end
  end
end
