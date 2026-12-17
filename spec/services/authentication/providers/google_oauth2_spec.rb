require "rails_helper"

RSpec.describe Authentication::Providers::GoogleOauth2, type: :service do
  let(:name) { "Ada Lovelace" }
  let(:email) { "ada.lovelace@example.com" }
  let(:auth_payload) do
    OmniAuth::AuthHash.new(
      provider: "google_oauth2",
      uid: "123456789",
      info: {
        name: name,
        email: email,
        image: "https://example.com/avatar.png"
      },
      extra: {
        raw_info: {}
      },
    )
  end
  let(:provider) { described_class.new(auth_payload) }

  describe "#new_user_data" do
    it "generates a clean username without a SHA-512 hash suffix while keeping google_oauth2_username unique" do
      user_data = provider.new_user_data

      expect(user_data[:username]).to eq("ada_lovelace")
      expect(user_data[:google_oauth2_username]).to eq(provider.user_nickname)
    end

    it "falls back to the next clean candidate when the primary name is already taken" do
      create(:user, username: "ada_lovelace")

      user_data = provider.new_user_data

      expect(user_data[:username]).to eq("adalovelace")
    end

    context "when name candidates are already taken" do
      it "appends a short numeric suffix without leaking the email local-part" do
        create(:user, username: "ada_lovelace")
        create(:user, username: "adalovelace")

        user_data = provider.new_user_data

        expect(user_data[:username]).to match(/\Aada_lovelace_\d+\z/)
      end
    end

    context "when the name has no ASCII username characters" do
      let(:name) { "山田 太郎" }
      let(:email) { "taro.yamada@example.com" }

      it "falls back to a random handle without leaking the email local-part" do
        allow(Users::UsernameGenerator).to receive(:call).and_call_original

        user_data = provider.new_user_data

        expect(Users::UsernameGenerator).to have_received(:call).with(%w[山田_太郎 山田太郎], skip_banished: true)
        expect(user_data[:username]).to match(/\A[a-z]{12}\z/)
      end
    end
  end
end
