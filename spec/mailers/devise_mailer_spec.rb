require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe DeviseMailer do
  include Devise::Controllers::UrlHelpers # Include Devise route helpers

  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let(:from_email_address) { "custom_noreply@forem.com" }
  let(:reply_to_email_address) { "custom_reply@forem.com" }
  let(:community_name) { "Forem Community" }
  let(:app_domain) { "funky-one-of-a-kind-domain-#{rand(100)}.com" }

  before do
    allow(Settings::Community).to receive(:community_name).and_return(community_name)
    allow(Settings::SMTP).to receive(:provided_minimum_settings?).and_return(true)
    allow(Settings::General).to receive(:app_domain).and_return(app_domain)
    allow(ForemInstance).to receive_messages(from_email_address: from_email_address,
                                             reply_to_email_address: reply_to_email_address)
    ActionMailer::Base.default_url_options[:host] = app_domain
    described_class.default_url_options[:host] = app_domain
  end

  describe "#reset_password_instructions" do
    let(:email) { described_class.reset_password_instructions(user, "test") }

    it "renders sender" do
      expected_from = "#{Settings::Community.community_name} <#{from_email_address}>"
      expect(email["from"].value).to eq(expected_from)
    end

    it "renders a reply to email address" do
      expect(email["reply_to"].value).to eq(reply_to_email_address)
    end

    it "renders proper URL" do
      expect(email.to_s).to include(Settings::General.app_domain)
    end

    it "does not include Ahoy click tracking parameters" do
      expect(email.to_s).not_to include("ahoy_click=true")
      expect(email.to_s).not_to include("/ahoy/click")
    end

    context "when triggered by an admin" do
      let(:admin_email) { described_class.reset_password_instructions(user, "test", admin_triggered_by: "AdminUser") }

      it "includes the admin-triggered explanation in the email body" do
        expect(admin_email.body.encoded).to include("An admin (AdminUser) requested this password reset")
      end
    end

    context "when not triggered by an admin" do
      it "does not include the admin-triggered explanation" do
        expect(email.body.encoded).not_to include("An admin (")
      end
    end
  end

  describe "#confirmation_instructions" do
    context "when it's a Forem creator" do
      let_it_be(:creator, refind: true) do
        create(:user, :without_profile, :super_admin, :creator, profile_image: nil)
      end
      let(:email) { described_class.confirmation_instructions(creator, "faketoken") }

      it "renders the correct body" do
        expect(email.body.to_s).to include("Hello! Once you've confirmed your email address, you'll be able to setup " \
                                           "your Forem Instance.")
      end

      it "renders proper URL" do
        expect(email.body.to_s).to include("confirmation_token=faketoken") # encoded URL
      end
    end

    context "when it's a user" do
      let(:email) { described_class.confirmation_instructions(user, "faketoken") }

      it "renders the correct body" do
        expect(email.to_s).to include("You can confirm your account email through the link below:")
      end

      it "renders proper URL" do
        expect(email.body.to_s).to include("confirmation_token=faketoken")
      end

      it "includes name in welcome email" do
        email = described_class.confirmation_instructions(user, "faketoken")
        body_html = CGI.unescapeHTML(email.body.to_s)
        expect(body_html).to include("Welcome #{user.name}")
      end

      it "does not include name in confirmation email if includes http" do
        user.update!(name: "Testing https://example.com")
        email = described_class.confirmation_instructions(user, "faketoken")
        expect(email.body.to_s).not_to include("https://example.com")
        expect(email.body.to_s).to include("Welcome!")
      end
    end

    context "when user has an onboarding_subforem_id" do
      let_it_be(:subforem) { create(:subforem, domain: "custom.example.com") }
      let_it_be(:user_with_subforem) do
        create(:user, :without_profile, profile_image: nil, onboarding_subforem_id: subforem.id)
      end
      let(:subforem_community_name) { "Custom Subforem" }
      let(:email) { described_class.confirmation_instructions(user_with_subforem, "faketoken") }

      before do
        allow(Settings::Community).to receive(:community_name)
          .with(subforem_id: subforem.id).and_return(subforem_community_name)
        allow(Subforem).to receive_messages(cached_id_to_domain_hash: { subforem.id => subforem.domain },
                                            cached_default_id: 1, cached_default_domain: "default.example.com")
      end

      it "uses the subforem's domain in the confirmation URL" do
        expect(email.body.to_s).to include(subforem.domain)
      end

      it "uses the subforem's community name in the sender" do
        expected_from = "#{subforem_community_name} <#{from_email_address}>"
        expect(email["from"].value).to eq(expected_from)
      end

      it "uses the subforem's community name in the subject" do
        expect(email.subject).to include(subforem_community_name)
      end
    end

    context "when user has no onboarding_subforem_id" do
      let_it_be(:user_without_subforem) do
        create(:user, :without_profile, profile_image: nil, onboarding_subforem_id: nil)
      end
      let(:default_subforem_domain) { "default.example.com" }
      let(:email) { described_class.confirmation_instructions(user_without_subforem, "faketoken") }

      before do
        allow(Subforem).to receive_messages(cached_default_id: 1, cached_default_domain: default_subforem_domain,
                                            cached_id_to_domain_hash: { 1 => default_subforem_domain })
      end

      it "falls back to the default subforem domain" do
        expect(email.body.to_s).to include(default_subforem_domain)
      end

      it "uses the default community name in the sender" do
        expected_from = "#{community_name} <#{from_email_address}>"
        expect(email["from"].value).to eq(expected_from)
      end
    end

    # Signup-time confirmations race the mlh identity link; Deliverable holds
    # them rather than mint an email-keyed Customer.io person. DeviseMailer is
    # not parameterized, so the replay must carry its positional args.
    context "when routed through Customer.io before the mlh identity exists" do
      before do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_APP_KEY").and_return("app-key")
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
      end

      after { FeatureFlag.remove(Deliverable::CUSTOMERIO_FLAG) }

      it "holds the email and sends it by MLH uid once linked" do
        held = described_class.confirmation_instructions(user, "faketoken").message
        expect(held.perform_deliveries).to be(false)

        omniauth_mock_mlh_payload
        create(:identity, provider: "mlh", user: user, uid: "core-7")
        replay = described_class.with(customerio_link_hold: 1).confirmation_instructions(user, "faketoken").message

        expect(replay.perform_deliveries).to be(true)
        expect(replay.delivery_method.settings[:identifiers]).to eq(id: "core-7")
      end

      it "still holds the confirmation mail of an unconfirmed new user" do
        fresh = create(:user, :without_profile, profile_image: nil, confirmed_at: nil)
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[fresh])

        message = described_class.confirmation_instructions(fresh, "faketoken").message

        expect(message.perform_deliveries).to be(false)
      end
    end

    # A confirmed user changing their address is not the signup race: nothing
    # is going to link an identity, so holding would end in a silent drop.
    context "when a confirmed user with no mlh identity changes their email under Customer.io" do
      let(:new_email) { "changed-#{SecureRandom.hex(4)}@example.com" }
      let(:message) do
        described_class.confirmation_instructions(user, "faketoken", to: user.unconfirmed_email).message
      end

      before do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_APP_KEY").and_return("app-key")
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
        user.update!(email: new_email)
        user.reload
      end

      after { FeatureFlag.remove(Deliverable::CUSTOMERIO_FLAG) }

      it "does not hold the reconfirmation mail" do
        expect { message }.not_to have_enqueued_mail(described_class, :confirmation_instructions)
        expect(message.perform_deliveries).to be(true)
      end

      it "does not log a dropped message even after the hold window" do
        allow(Rails.logger).to receive(:warn)
        described_class.with(customerio_link_hold: Deliverable::CUSTOMERIO_LINK_HOLD_ATTEMPTS)
          .confirmation_instructions(user, "faketoken", to: new_email).message

        expect(Rails.logger).not_to have_received(:warn).with(/dropped/)
      end
    end
  end

  describe "#invitation_instructions" do
    let(:token) { "some_token" }
    let(:custom_invite_message) { "Join our community!!" }
    let(:custom_invite_footnote) { "Looking forward to seeing you!!" }
    let(:custom_invite_subject) { "You've Been Invited" }

    let(:opts) do
      {
        custom_invite_message: custom_invite_message,
        custom_invite_footnote: custom_invite_footnote,
        custom_invite_subject: custom_invite_subject
      }
    end

    let(:email) { described_class.invitation_instructions(user, token, opts) }

    it "uses the custom invite subject if provided" do
      expect(email.subject).to eq(custom_invite_subject)
    end

    it "falls back to default subject if custom subject is not provided" do
      email_without_custom_subject = described_class.invitation_instructions(user, token, {})
      expect(email_without_custom_subject.subject).to eq("Invitation Instructions")
    end

    it "includes the custom invite message if provided" do
      expect(email.body.encoded).to include(custom_invite_message)
    end

    it "does not include overridden default message if invite message is provided" do
      default_msg = "<p>#{I18n.t('devise.mailer.invitation_instructions.accept_instructions')}"
      expect(email.body.encoded).not_to include(default_msg)
    end

    it "includes the custom invite footnote if provided" do
      expect(email.body.encoded).to include(custom_invite_footnote)
    end
  end

  describe "edge cases" do
    context "when multiple users have different subforems" do
      let!(:subforem1) { create(:subforem, domain: "subforem1.example.com") }
      let!(:subforem2) { create(:subforem, domain: "subforem2.example.com") }
      let(:community_name1) { "Community One" }
      let(:community_name2) { "Community Two" }
      let(:user1) { create(:user, onboarding_subforem_id: subforem1.id) }
      let(:user2) { create(:user, onboarding_subforem_id: subforem2.id) }

      before do
        allow(Subforem).to receive_messages(cached_id_to_domain_hash: {
                                              subforem1.id => subforem1.domain,
                                              subforem2.id => subforem2.domain
                                            }, cached_default_domain: "default.example.com")
        allow(Settings::Community).to receive(:community_name)
          .with(subforem_id: subforem1.id).and_return(community_name1)
        allow(Settings::Community).to receive(:community_name)
          .with(subforem_id: subforem2.id).and_return(community_name2)
      end

      it "sends emails to each user with their respective subforem" do
        email1 = described_class.confirmation_instructions(user1, "token1")
        email2 = described_class.confirmation_instructions(user2, "token2")

        expect(email1.body.to_s).to include(subforem1.domain)
        expect(email2.body.to_s).to include(subforem2.domain)

        expect(email1.subject).to include(community_name1)
        expect(email2.subject).to include(community_name2)
      end
    end

    context "when user has an invalid subforem_id" do
      let(:user_with_invalid_subforem) { create(:user, onboarding_subforem_id: 999_999) }
      let!(:default_subforem) { create(:subforem, domain: "default.example.com") }

      before do
        allow(Subforem).to receive_messages(
          cached_default_id: default_subforem.id,
          cached_id_to_domain_hash: { default_subforem.id => default_subforem.domain },
          cached_default_domain: default_subforem.domain,
        )
      end

      it "falls back to default subforem" do
        email = described_class.confirmation_instructions(user_with_invalid_subforem, "token")
        expect(email.body.to_s).to include(default_subforem.domain)
      end
    end

    context "when domain already includes port number" do
      let!(:subforem) { create(:subforem, domain: "dev.example.com:#{URL.dev_port}") }
      let(:user_with_subforem) { create(:user, onboarding_subforem_id: subforem.id) }

      before do
        allow(Subforem).to receive_messages(
          cached_default_id: subforem.id,
          cached_id_to_domain_hash: { subforem.id => subforem.domain },
          cached_default_domain: subforem.domain,
        )
        allow(Rails.env).to receive(:development?).and_return(true)
      end

      it "doesn't add the development port twice" do
        email = described_class.confirmation_instructions(user_with_subforem, "token")
        expect(email.body.to_s).not_to include(":#{URL.dev_port}:#{URL.dev_port}")
        expect(email.body.to_s).to include("dev.example.com:#{URL.dev_port}")
      end
    end

    context "when routed through Customer.io" do
      before do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_APP_KEY").and_return("app-key")
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
        link_mlh_identity(user)
      end

      after { FeatureFlag.remove(Deliverable::CUSTOMERIO_FLAG) }

      it "disables Customer.io link tracking on security emails" do
        email = described_class.reset_password_instructions(user, "test")

        expect(email.message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
        expect(email.message.delivery_method.settings[:tracked]).to be(false)
      end
    end

    context "when routed through Customer.io transactional templates" do
      before_all do
        create(:identity, provider: "mlh", user: user, uid: "core-#{user.id}",
                          auth_data_dump: OmniauthHelpers::OMNIAUTH_PAYLOAD_MLH.dup)
      end

      before do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_APP_KEY").and_return("app-key")
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
      end

      after { FeatureFlag.remove(Deliverable::CUSTOMERIO_FLAG) }

      it "routes #confirmation_instructions through the Customer.io confirmation template", :aggregate_failures do
        email = described_class.confirmation_instructions(user, "faketoken")
        settings = email.message.delivery_method.settings

        expect(settings[:transactional_message_id]).to eq("dev_confirmation_instructions")
        expect(settings[:tracked]).to be(false)
        expect(settings[:message_data]["confirmation_url"]).to include("confirmation_token=faketoken")
        expect(settings[:message_data]["name"]).to eq(user.name)
        expect(settings[:message_data]["community_name"]).to eq(community_name)
      end

      it "routes #reset_password_instructions through the Customer.io reset password template", :aggregate_failures do
        email = described_class.reset_password_instructions(user, "resettoken", admin_triggered_by: "AdminUser")
        settings = email.message.delivery_method.settings

        expect(settings[:transactional_message_id]).to eq("dev_reset_password_instructions")
        expect(settings[:tracked]).to be(false)
        expect(settings[:message_data]["reset_url"]).to include("reset_password_token=resettoken")
        expect(settings[:message_data]["name"]).to eq(user.name)
        expect(settings[:message_data]["community_name"]).to eq(community_name)
        expect(settings[:message_data]["admin_triggered_by"]).to eq("AdminUser")
      end

      it "routes #unlock_instructions through the Customer.io unlock template", :aggregate_failures do
        email = described_class.unlock_instructions(user, "unlocktoken")
        settings = email.message.delivery_method.settings

        expect(settings[:transactional_message_id]).to eq("dev_unlock_instructions")
        expect(settings[:tracked]).to be(false)
        expect(settings[:message_data]["unlock_url"]).to include("unlock_token=unlocktoken")
        expect(settings[:message_data]["name"]).to eq(user.name)
        expect(settings[:message_data]["community_name"]).to eq(community_name)
      end

      it "routes #invitation_instructions through the Customer.io invitation template", :aggregate_failures do
        email = described_class.invitation_instructions(user, "invitetoken", {})
        settings = email.message.delivery_method.settings

        expect(settings[:transactional_message_id]).to eq("dev_invitation_instructions")
        expect(settings[:tracked]).to be(false)
        expect(settings[:message_data]["invite_url"]).to include("invitation_token=invitetoken")
        expect(settings[:message_data]["community_name"]).to eq(community_name)
      end

      it "includes the custom invite message and footnote in message_data when provided" do
        opts = { custom_invite_message: "Join our community!!",
                 custom_invite_footnote: "Looking forward to seeing you!!" }
        email = described_class.invitation_instructions(user, "invitetoken", opts)
        settings = email.message.delivery_method.settings

        expect(settings[:message_data]["custom_message"]).to eq("Join our community!!")
        expect(settings[:message_data]["custom_footnote"]).to eq("Looking forward to seeing you!!")
      end

      it "omits the custom message and footnote from message_data when absent" do
        email = described_class.invitation_instructions(user, "invitetoken", {})
        settings = email.message.delivery_method.settings

        expect(settings[:message_data]["custom_message"]).to be_nil
        expect(settings[:message_data]["custom_footnote"]).to be_nil
      end
    end

    context "when reset_password_instructions uses a subforem" do
      let!(:subforem) { create(:subforem, domain: "reset.example.com") }
      let(:user_with_subforem) { create(:user, onboarding_subforem_id: subforem.id) }

      before do
        allow(Subforem).to receive_messages(
          cached_default_id: subforem.id,
          cached_id_to_domain_hash: { subforem.id => subforem.domain },
          cached_default_domain: subforem.domain,
        )
        allow(Settings::General).to receive(:app_domain).and_return("fallback.example.com")
      end

      it "uses subforem domain in reset password link" do
        email = described_class.reset_password_instructions(user_with_subforem, "reset_token")
        expect(email.body.to_s).to include(subforem.domain)
      end
    end

    context "when the recipient's own subforem differs from the default subforem" do
      let_it_be(:default_subforem) { create(:subforem, domain: "default-instance.example.com") }
      let_it_be(:user_subforem) { create(:subforem, domain: "user-specific.example.com") }
      let_it_be(:user_with_subforem) do
        create(:user, :without_profile, profile_image: nil, onboarding_subforem_id: user_subforem.id)
      end

      before do
        allow(Subforem).to receive_messages(
          cached_default_id: default_subforem.id,
          cached_default_domain: default_subforem.domain,
          cached_id_to_domain_hash: {
            default_subforem.id => default_subforem.domain,
            user_subforem.id => user_subforem.domain
          },
        )
      end

      it "uses the default subforem's domain (not the recipient's) in the reset password link" do
        email = described_class.reset_password_instructions(user_with_subforem, "reset_token")

        expect(email.body.to_s).to include(default_subforem.domain)
        expect(email.body.to_s).not_to include(user_subforem.domain)
      end

      it "uses the default subforem's domain (not the recipient's) in the unlock link" do
        email = described_class.unlock_instructions(user_with_subforem, "unlock_token")

        expect(email.body.to_s).to include(default_subforem.domain)
        expect(email.body.to_s).not_to include(user_subforem.domain)
      end
    end
  end
end
