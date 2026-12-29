require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Deliverable do
  before do
    stub_const("DeliverableTestMailer", Class.new(ApplicationMailer) do
      def test_email
        customerio_delivery_options(params[:customerio_options]) if params[:customerio_options]
        # rubocop:disable Rails/I18nLocaleTexts -- filler content for a test-only mailer, not user-facing copy
        mail(to: params[:to], subject: "Test subject", body: "Test body")
        # rubocop:enable Rails/I18nLocaleTexts
      end
    end)
  end

  def built_message(to:, customerio_options: nil, **params)
    DeliverableTestMailer.with(to: to, customerio_options: customerio_options, **params).test_email.message
  end

  context "when CUSTOMERIO_APP_KEY is not configured" do
    it "merges SMTP settings into the delivery method, exactly as before" do
      message = built_message(to: "anyone@example.com")
      expect(message.delivery_method).not_to be_a(DeliveryMethods::CustomerIo)
      expect(message.delivery_method.settings).to include(Settings::SMTP.settings)
    end
  end

  context "when CUSTOMERIO_APP_KEY is configured" do
    let_it_be(:user, refind: true) do
      RequestStore.clear!
      create(:user, :without_profile, profile_image: nil)
    end
    let_it_be(:user_identity) do
      create(:identity, provider: "mlh", user: user, uid: "core-99",
                        auth_data_dump: OmniauthHelpers::OMNIAUTH_PAYLOAD_MLH.dup)
    end

    before do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_APP_KEY").and_return("app-key")
    end

    after { FeatureFlag.remove(Deliverable::CUSTOMERIO_FLAG) }

    it "routes through Customer.io when the flag is enabled for the recipient user" do
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])

      message = built_message(to: user.email)

      expect(message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
      expect(message.delivery_method.settings[:identifiers]).to eq(id: "core-99")
      expect(message.perform_deliveries).to be(true)
    end

    it "asks Core for the recipient's Customer.io profile before sending by their Core id" do
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
      FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[user])
      Settings::General.customerio_cdp_enabled = true
      allow(Trackable::Registry).to receive(:active_names).and_return([:any])
      allow(Trackable::DispatchWorker).to receive(:perform_async)

      with_trackable_events { built_message(to: user.email) }

      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_customerio_profile_requested", [user.id], anything, anything)
    ensure
      FeatureFlag.remove(:dev_core_user_sync)
    end

    describe "a user recipient without an mlh identity yet" do
      let_it_be(:unlinked, refind: true) { create(:user, :without_profile, profile_image: nil) }

      before { FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[unlinked]) }

      it "is not sent now, so no email-keyed Customer.io person is minted" do
        message = built_message(to: unlinked.email)

        expect(message.perform_deliveries).to be(false)
        expect(message.delivery_method).not_to be_a(DeliveryMethods::CustomerIo)
      end

      it "re-enqueues the same mailer call to retry once the link lands" do
        expect { built_message(to: unlinked.email) }
          .to have_enqueued_mail(DeliverableTestMailer, :test_email)
          .with(params: { to: unlinked.email, customerio_options: nil, customerio_link_hold: 1 }, args: [])
      end

      it "drops the message once the hold attempts are exhausted" do
        expect do
          DeliverableTestMailer
            .with(to: unlinked.email, customerio_link_hold: Deliverable::CUSTOMERIO_LINK_HOLD_ATTEMPTS)
            .test_email.message
        end.not_to have_enqueued_mail(DeliverableTestMailer, :test_email)
      end

      it "still resolves the recipient user via find_user_for_email when the To address is an unconfirmed email" do
        message = DeviseMailer.confirmation_instructions(unlinked, "faketoken", to: "pending@example.com").message

        expect(message.perform_deliveries).to be(false)
        expect(message.delivery_method).not_to be_a(DeliveryMethods::CustomerIo)
      end
    end

    describe "security mail to a confirmed, unlinked account outside the DEV -> Core sync" do
      let_it_be(:changer, refind: true) { create(:user, :without_profile, profile_image: nil) }
      let(:new_email) { "changed-#{SecureRandom.hex(4)}@example.com" }

      before do
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[changer])
        changer.update!(email: new_email)
      end

      it "sends the email-change confirmation now, keyed by the new address" do
        message = DeviseMailer.confirmation_instructions(changer, "faketoken", to: new_email).message

        expect(message.perform_deliveries).to be(true)
        expect(message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
        expect(message.delivery_method.settings[:identifiers]).to eq(email: new_email)
      end

      it "sends password reset and unlock mail now, keyed by the address on file", :aggregate_failures do
        [
          DeviseMailer.reset_password_instructions(changer, "faketoken").message,
          DeviseMailer.unlock_instructions(changer, "faketoken").message,
        ].each do |message|
          expect(message.perform_deliveries).to be(true)
          expect(message.delivery_method.settings[:identifiers]).to eq(email: changer.email)
          expect(message.delivery_method.settings[:disable_message_retention]).to be(true)
        end
      end

      it "still holds a confirmation going to some other address" do
        message = DeviseMailer.confirmation_instructions(changer, "faketoken", to: "other@example.com").message

        expect(message.perform_deliveries).to be(false)
      end
    end

    describe "security mail to a confirmed, unlinked account in the DEV -> Core sync" do
      let_it_be(:changer, refind: true) { create(:user, :without_profile, profile_image: nil) }
      let(:new_email) { "changed-#{SecureRandom.hex(4)}@example.com" }

      before do
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[changer])
        changer.update!(email: new_email)
        Settings::General.customerio_cdp_enabled = true
        FeatureFlag.enable(:dev_core_user_sync)
      end

      after do
        Settings::General.customerio_cdp_enabled = false
        FeatureFlag.remove(:dev_core_user_sync)
      end

      it "holds briefly and asks Core to sync the account now", :aggregate_failures do
        allow(changer).to receive(:track!)

        expect { DeviseMailer.reset_password_instructions(changer, "faketoken").message }
          .to have_enqueued_mail(DeviseMailer, :reset_password_instructions)
        expect(changer).to have_received(:track!).with("user_updated").once
      end

      it "does not re-request a sync on later holds" do
        allow(changer).to receive(:track!)

        DeviseMailer.with(customerio_link_hold: 1).reset_password_instructions(changer, "faketoken").message

        expect(changer).not_to have_received(:track!)
      end

      it "sends keyed by email once the short hold is used up, instead of dropping" do
        message = nil
        expect do
          message = DeviseMailer.with(customerio_link_hold: Deliverable::SECURITY_LINK_HOLD_ATTEMPTS)
            .reset_password_instructions(changer, "faketoken").message
        end.not_to have_enqueued_mail(DeviseMailer, :reset_password_instructions)

        expect(message.perform_deliveries).to be(true)
        expect(message.delivery_method.settings[:identifiers]).to eq(email: changer.email)
      end

      it "keeps the full hold for non-security mail" do
        message = DeliverableTestMailer
          .with(to: changer.email, customerio_link_hold: Deliverable::SECURITY_LINK_HOLD_ATTEMPTS)
          .test_email.message

        expect(message.perform_deliveries).to be(false)
      end
    end

    it "passes customerio_delivery_options through to the delivery method" do
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])

      message = built_message(
        to: user.email,
        customerio_options: { transactional_message_id: "dev_test", message_data: { "a" => 1 } },
      )

      expect(message.delivery_method.settings[:transactional_message_id]).to eq("dev_test")
      expect(message.delivery_method.settings[:message_data]).to eq("a" => 1)
    end

    it "falls back to SMTP when the flag is not enabled for the recipient" do
      other_user = create(:user, :without_profile, profile_image: nil)
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[other_user])

      message = built_message(to: user.email)

      expect(message.delivery_method).not_to be_a(DeliveryMethods::CustomerIo)
      expect(message.delivery_method.settings).to include(Settings::SMTP.settings)
    end

    it "uses the flag's global gate for recipients who are not users" do
      message = built_message(to: "stranger@example.com")
      expect(message.delivery_method).not_to be_a(DeliveryMethods::CustomerIo)

      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG)
      message = built_message(to: "stranger@example.com")
      expect(message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
      expect(message.delivery_method.settings[:identifiers]).to eq(email: "stranger@example.com")
    end

    it "keys a recipient who is no longer a user by the Customer.io id passed in" do
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG)

      message = built_message(to: "deleted@example.com", customerio_id: "core-42")

      expect(message.delivery_method.settings[:identifiers]).to eq(id: "core-42")
    end

    it "matches the recipient user case-insensitively" do
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])

      message = built_message(to: user.email.upcase)

      expect(message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
    end

    it "still records Ahoy delivery tracking (EmailMessage) when routed through Customer.io" do
      FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
      api_client = instance_double(Customerio::APIClient, send_email: { "delivery_id" => "x" })
      stub_const("CUSTOMERIO_API", api_client)

      expect do
        DeliverableTestMailer.with(to: user.email).test_email.deliver_now
      end.to change(EmailMessage, :count).by(1)

      expect(api_client).to have_received(:send_email)
    end

    # CUSTOMERIO_FLAG chooses Customer.io over SMTP; the mailer's own
    # declaration chooses which Customer.io product renders and sends. A mailer
    # belonging to an event-triggered campaign names the event instead of a
    # transactional message.
    describe "Track-event switching" do
      let(:event_options) do
        { customerio_event_name: "digest_ready", message_data: { "a" => 1 } }
      end

      before do
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_SITE_ID").and_return("site")
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_TRACK_API_KEY").and_return("track-key")
      end

      it "routes a mailer that names an event to the event delivery method" do
        message = built_message(to: user.email, customerio_options: event_options)

        expect(message.delivery_method).to be_a(DeliveryMethods::CustomerIoEvent)
        expect(message.delivery_method.settings[:customerio_event_name]).to eq("digest_ready")
        expect(message.delivery_method.settings[:identifiers]).to eq(id: "core-99")
        expect(message.perform_deliveries).to be(true)
      end

      # The whole design rests on this: Rails keeps owning who/what/when
      # because AhoyEmail::Observer writes its row after any delivery method
      # returns, so send counts and the digest's suppression gate survive
      # handing rendering to a campaign.
      it "still records Ahoy delivery tracking (EmailMessage) on the event path" do
        track_client = instance_double(Customerio::Client, batch: nil)
        stub_const("CUSTOMERIO_TRACK_API", track_client)

        expect do
          DeliverableTestMailer.with(to: user.email, customerio_options: event_options).test_email.deliver_now
        end.to change(EmailMessage, :count).by(1)

        expect(track_client).to have_received(:batch)
      end

      it "keeps a mailer that names no event on the transactional path" do
        message = built_message(
          to: user.email,
          customerio_options: { transactional_message_id: "dev_test" },
        )

        expect(message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
      end

      # The Track API authenticates separately from the App API, so a Forem
      # holding only the App key must keep every mailer on the transactional
      # path rather than reach for a client with no auth.
      it "stays on the transactional path when the Track API is not configured" do
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_TRACK_API_KEY").and_return(nil)

        message = built_message(to: user.email, customerio_options: event_options)

        expect(message.delivery_method).to be_a(DeliveryMethods::CustomerIo)
      end

      # DeliveryMethods::CustomerIo merges its settings straight into the
      # send_email payload; the App API defines no such field, so the request
      # must not carry it to Customer.io.
      it "keeps customerio_event_name out of the transactional send_email payload" do
        allow(ApplicationConfig).to receive(:[]).with("CUSTOMERIO_TRACK_API_KEY").and_return(nil)
        api_client = instance_double(Customerio::APIClient, send_email: { "delivery_id" => "x" })
        stub_const("CUSTOMERIO_API", api_client)

        DeliverableTestMailer.with(to: user.email, customerio_options: event_options).test_email.deliver_now

        request = nil
        expect(api_client).to have_received(:send_email) { |req| request = req }
        expect(request.message).not_to have_key(:customerio_event_name)
      end
    end

    describe "layout message data" do
      before do
        stub_const("DeliverableLayoutTestMailer", Class.new(ApplicationMailer) do
          def test_email
            @user = params[:user]
            customerio_delivery_options(
              transactional_message_id: "dev_test",
              message_data: params[:message_data] || {},
            )
            # rubocop:disable Rails/I18nLocaleTexts -- filler content for a test-only mailer, not user-facing copy
            mail(to: @user.email, subject: "Test subject", body: "Test body")
            # rubocop:enable Rails/I18nLocaleTexts
          end
        end)
        FeatureFlag.enable(Deliverable::CUSTOMERIO_FLAG, FeatureFlag::Actor[user])
      end

      def layout_data(message_data: nil)
        DeliverableLayoutTestMailer
          .with(user: user, message_data: message_data)
          .test_email.message.delivery_method.settings[:message_data]
      end

      it "supplies the greeting and footer keys that the Customer.io layout renders" do
        data = layout_data

        expect(data["name"]).to eq(user.name)
        expect(data["signed_up_with_html"]).to include("magic link")
        expect(data["notification_settings_url"]).to include("/settings")
      end

      it "lets a mailer's own message_data win over the layout defaults" do
        expect(layout_data(message_data: { "name" => "Override" })["name"]).to eq("Override")
      end

      it "omits layout data when the mailer does not set @user" do
        settings = built_message(
          to: user.email,
          customerio_options: { transactional_message_id: "dev_test", message_data: { "a" => 1 } },
        ).delivery_method.settings

        expect(settings[:message_data]).to eq("a" => 1)
      end

      # DeviseMailer descends from Devise::Mailer, so it renders without
      # layouts/mailer.html.erb and without AuthenticationHelper -- its security
      # emails have never carried this footer. Note Devise's
      # initialize_from_record still sets @user, so the ivar alone is not a
      # reliable signal for the guard.
      it "omits layout data for DeviseMailer" do
        message = DeviseMailer.reset_password_instructions(user, "token").message

        expect(message.delivery_method.settings[:message_data].keys)
          .not_to include("signed_up_with_html")
      end

      it "omits the footer on magic_link, matching layouts/mailer.html.erb" do
        user.update_columns(sign_in_token: "12345678", sign_in_token_sent_at: Time.current)

        message = VerificationMailer.with(user_id: user.id).magic_link.message

        expect(message.delivery_method.settings[:message_data].keys)
          .not_to include("signed_up_with_html")
      end
    end
  end
end
