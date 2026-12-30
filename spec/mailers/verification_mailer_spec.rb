require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe VerificationMailer do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:subforem) { create(:subforem, domain: "custom.example.com") }
  let_it_be(:user_with_subforem, refind: true) do
    create(:user, :without_profile, profile_image: nil, onboarding_subforem_id: subforem.id)
  end
  let(:from_email_address) { "custom_noreply@forem.com" }
  let(:reply_to_email_address) { "support@forem.com" }
  let(:community_name) { "Forem Community" }

  def stub_subforem_branding(community:, reply_to: false)
    allow(Subforem).to receive_messages(
      cached_default_id: subforem.id,
      cached_id_to_domain_hash: { subforem.id => subforem.domain },
      cached_default_domain: subforem.domain,
    )
    allow(Settings::Community).to receive(:community_name).with(subforem_id: subforem.id).and_return(community)
    if reply_to
      allow(ForemInstance).to receive_messages(from_email_address: from_email_address,
                                               reply_to_email_address: reply_to_email_address)
    else
      allow(ForemInstance).to receive(:from_email_address).and_return(from_email_address)
    end
  end

  describe "#account_ownership_verification_email" do
    before do
      allow(Settings::SMTP).to receive_messages(provided_minimum_settings?: true,
                                                from_email_address: from_email_address)
      allow(Settings::Community).to receive(:community_name).and_return(community_name)
    end

    it "works correctly", :aggregate_failures do
      email = described_class.with(user_id: user.id).account_ownership_verification_email

      expect(email.subject).not_to be_nil
      expect(email.to).to eq([user.email])
      expect(email.from).to eq([from_email_address])
      from = "#{community_name} Email Verification <#{from_email_address}>"
      expect(email["from"].value).to eq(from)
    end

    context "with subforem-specific branding" do
      let(:subforem_community_name) { "Custom Community" }

      before { stub_subforem_branding(community: subforem_community_name) }

      it "uses subforem's community name in subject and from" do
        email = described_class.with(user_id: user_with_subforem.id).account_ownership_verification_email

        expect(email.subject).to include(subforem_community_name)
        expect(email["from"].value).to include(subforem_community_name)
      end

      it "uses subforem's domain in verification link" do
        email = described_class.with(user_id: user_with_subforem.id).account_ownership_verification_email

        expect(email.body.encoded).to include(subforem.domain)
      end
    end
  end

  describe "Customer.io delivery" do
    before do
      allow(Settings::SMTP).to receive(:provided_minimum_settings?).and_return(true)
      allow(Settings::Community).to receive(:community_name).and_return(community_name)
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_APP_KEY").and_return("app-key")
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
    end

    after { FeatureFlag.remove(Deliverable::CUSTOMERIO_FLAG) }

    it "routes account_ownership_verification_email through Customer.io without link tracking", :aggregate_failures do
      link_mlh_identity(user)
      email = described_class.with(user_id: user.id).account_ownership_verification_email
      settings = email.message.delivery_method.settings

      expect(email.message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
      expect(settings[:tracked]).to be(false)
      expect(settings[:transactional_message_id]).to eq("dev_account_ownership_verification")
      expect(settings[:message_data]["verification_url"]).to include("verify_email_ownership")
      expect(settings[:message_data]["verification_url"]).to include(user.username)
      expect(settings[:message_data]["username"]).to eq(user.username)
      expect(settings[:message_data]["community_name"]).to eq(community_name)
    end

    it "routes magic_link through its Customer.io template", :aggregate_failures do
      link_mlh_identity(user)
      user.update_columns(sign_in_token: "valid_token", sign_in_token_sent_at: Time.current)
      email = described_class.with(user_id: user.id).magic_link
      settings = email.message.delivery_method.settings

      expect(email.message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
      expect(settings[:transactional_message_id]).to eq("dev_magic_link")
      expect(settings[:tracked]).to be(false)
      expect(settings[:message_data]["sign_in_token"]).to eq("valid_token")
      expect(settings[:message_data]["magic_link_url"]).to include("valid_token")
      expect(settings[:message_data]["community_name"]).to eq(community_name)
    end

    it "stops customerio_link_hold retries when sign_in_token was already consumed or expired" do
      user.update_columns(sign_in_token: nil, sign_in_token_sent_at: nil)

      expect do
        email = described_class.with(user_id: user.id, customerio_link_hold: 8).magic_link
        expect(email.message).to be_a(ActionMailer::Base::NullMail)
      end.not_to have_enqueued_mail(described_class, :magic_link)
    end
  end

  describe "Customer.io magic link delivery without an MLH identity" do
    before do
      allow(ForemInstance).to receive(:customerio_enabled?).and_return(true)
      allow(Settings::General).to receive(:customerio_cdp_enabled).and_return(true)
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
      FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[user])
      user.update_columns(sign_in_token: "valid_token", sign_in_token_sent_at: Time.current)
    end

    def magic_link(attempt:)
      described_class.with(user_id: user.id, customerio_link_hold: attempt).magic_link.message
    end

    it "waits briefly for an MLH identity and then sends to the confirmed DEV address", :aggregate_failures do
      expect do
        expect(magic_link(attempt: 0).perform_deliveries).to be(false)
      end.to have_enqueued_mail(described_class, :magic_link)

      message = nil
      expect do
        message = magic_link(attempt: Deliverable::SECURITY_LINK_HOLD_ATTEMPTS)
      end.not_to have_enqueued_mail(described_class, :magic_link)

      expect(message.perform_deliveries).to be(true)
      expect(message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
      expect(message.delivery_method.settings).to include(
        identifiers: { email: user.email },
        tracked: false,
        disable_message_retention: true,
      )
      expect(user.identities.where(provider: "mlh")).to be_empty
    end

    it "continues to hold mail to a new, unconfirmed account" do
      user.update_columns(confirmed_at: nil)

      expect(magic_link(attempt: Deliverable::SECURITY_LINK_HOLD_ATTEMPTS).perform_deliveries).to be(false)
    end

    it "does not use the fallback for a DEV-suspended account" do
      user.add_role(:suspended)

      expect(magic_link(attempt: Deliverable::SECURITY_LINK_HOLD_ATTEMPTS).perform_deliveries).to be(false)
    end
  end

  describe "#magic_link" do
    before do
      allow(Settings::SMTP).to receive_messages(
        provided_minimum_settings?: true,
        from_email_address: from_email_address,
        reply_to_email_address: reply_to_email_address,
      )
      allow(Settings::Community).to receive(:community_name).and_return(community_name)
    end

    it "sends a magic link email", :aggregate_failures do
      user.update_columns(sign_in_token: "valid_token", sign_in_token_sent_at: Time.current)
      email = described_class.with(user_id: user.id).magic_link

      expect(email.subject).to eq("Sign in to #{community_name} with a magic code")
      expect(email.to).to eq([user.email])
      expect(email.reply_to).to eq([reply_to_email_address])
    end

    it "does not include the generic magic link copy" do
      user.update_columns(sign_in_token: "valid_token", sign_in_token_sent_at: Time.current)
      email = described_class.with(user_id: user.id).magic_link

      expect(email.body.encoded).not_to include("Not signed-in on this device?")
    end

    it "skips sending when sign_in_token has already been consumed" do
      user.update_columns(sign_in_token: nil, sign_in_token_sent_at: nil)
      email = described_class.with(user_id: user.id).magic_link

      expect(email.message).to be_a(ActionMailer::Base::NullMail)
    end

    it "skips sending when sign_in_token has expired" do
      user.update_columns(
        sign_in_token: "expired_token",
        sign_in_token_sent_at: (MagicLinksController::SIGN_IN_TOKEN_TTL + 1.minute).ago,
      )
      email = described_class.with(user_id: user.id).magic_link

      expect(email.message).to be_a(ActionMailer::Base::NullMail)
    end

    context "with subforem-specific branding" do
      let(:subforem_community_name) { "Magic Community" }

      before do
        user_with_subforem.update_columns(sign_in_token: "valid_token", sign_in_token_sent_at: Time.current)
        stub_subforem_branding(community: subforem_community_name, reply_to: true)
      end

      it "uses subforem's community name and domain across headers, body, and magic link URL", :aggregate_failures do
        email = described_class.with(user_id: user_with_subforem.id).magic_link

        expect(email.subject).to eq("Sign in to #{subforem_community_name} with a magic code")
        expect(email["from"].value).to include(subforem_community_name)
        expect(email.body.encoded).to include(subforem_community_name, subforem.domain, "valid_token")
      end
    end

    context "with nil onboarding_subforem_id" do
      let(:default_community_name) { "Default Community" }

      before do
        user.update_columns(onboarding_subforem_id: nil, sign_in_token: "test_token",
                            sign_in_token_sent_at: Time.current)
        stub_subforem_branding(community: default_community_name, reply_to: true)
      end

      it "falls back to default subforem's community name" do
        email = described_class.with(user_id: user.id).magic_link

        expect(email.subject).to include(default_community_name)
      end

      it "falls back to default subforem's domain" do
        email = described_class.with(user_id: user.id).magic_link

        expect(email.body.encoded).to include(subforem.domain)
      end
    end
  end
end
