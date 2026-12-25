# spec/workers/emails/drip_email_worker_spec.rb
require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Emails::DripEmailWorker, type: :worker do
  let(:worker) { described_class.new }
  let(:mailer) { double }
  let(:message_delivery) { double }

  let_it_be(:custom_onboarding_id) { 42 }
  let_it_be(:stubbed_default_id) { 999 }

  before do
    allow(Subforem).to receive(:cached_default_id).and_return(stubbed_default_id)
    allow(CustomMailer).to receive(:with).and_return(mailer)
    allow(mailer).to receive(:custom_email).and_return(message_delivery)
    allow(message_delivery).to receive(:deliver_now)
    allow(FeatureFlag).to receive(:enabled?).with("onboarding_drip_emails").and_return(true)
  end

  include_examples "#enqueues_on_correct_queue", "medium_priority"

  describe "#perform" do
    let_it_be(:default_email_day_1, refind: true) do
      RequestStore.clear!
      create(:email, type_of: "onboarding_drip", drip_day: 1, subject: "Default Day 1",
                     body: "Default Content", onboarding_subforem_id: nil)
    end
    let_it_be(:custom_email_day_1, refind: true) do
      create(:email, type_of: "onboarding_drip", drip_day: 1, subject: "Custom Day 1",
                     body: "Custom Content", onboarding_subforem_id: custom_onboarding_id)
    end
    let_it_be(:default_email_day_2, refind: true) do
      create(:email, type_of: "onboarding_drip", drip_day: 2, subject: "Default Day 2",
                     body: "Default Content 2", onboarding_subforem_id: nil)
    end
    let_it_be(:drip_users) do
      base = { profile_image: nil, onboarding_subforem_id: nil }
      make = ->(**over) { create(:user, :without_profile, :with_newsletters, **base, **over) }
      {
        day_1_in_window: make.call(registered_at: 24.5.hours.ago),
        day_1_custom: make.call(registered_at: 24.5.hours.ago, onboarding_subforem_id: custom_onboarding_id),
        day_1_stubbed: make.call(registered_at: 24.5.hours.ago, onboarding_subforem_id: stubbed_default_id),
        day_1_out_of_window: make.call(registered_at: 26.hours.ago),
        day_2_in_window: make.call(registered_at: 48.5.hours.ago),
        day_2_out_of_window: make.call(registered_at: 50.hours.ago),
        recent_email: make.call(registered_at: 24.5.hours.ago)
      }
    end
    let_it_be(:recent_email_message) { create(:email_message, user: drip_users[:recent_email], sent_at: 11.hours.ago) }

    def expected_drip_args(user, email)
      hash_including(
        user: user, subject: email.subject, content: email.body, type_of: email.type_of,
        email_id: email.id, from_name: "Onboarding", override_footer_html: false, custom_email_footer: nil
      )
    end

    it "sends the default template to users with nil onboarding_subforem_id" do
      worker.perform
      expect(CustomMailer).to have_received(:with).with(
        expected_drip_args(drip_users[:day_1_in_window], default_email_day_1),
      ).once
    end

    it "does not wrap email delivery in a synchronous_commit_off transaction" do
      allow(ApplicationRecord).to receive(:with_synchronous_commit_off)
      worker.perform
      expect(ApplicationRecord).not_to have_received(:with_synchronous_commit_off)
    end

    it "does not send a drip template to a draft or outside an approved manual audience" do
      draft = create(:audience_segment, review_state: :draft)
      recipient = create(:user, :without_profile, :with_newsletters, profile_image: nil, registered_at: 24.5.hours.ago)
      draft.segmented_users.create!(user: recipient)
      default_email_day_1.update_column(:audience_segment_id, draft.id)

      worker.perform
      expect(CustomMailer).not_to have_received(:with).with(hash_including(email_id: default_email_day_1.id))

      draft.approve!(review_token: draft.reload.review_token)
      worker.perform
      expect(CustomMailer).to have_received(:with).with(hash_including(email_id: default_email_day_1.id)).once
      expect(CustomMailer).to have_received(:with)
        .with(hash_including(user: recipient, email_id: default_email_day_1.id))
    end

    it "skips an ineligible earlier template and sends the next one for the same subforem and day" do
      draft = create(:audience_segment, review_state: :draft)
      draft.segmented_users.create!(user: create(:user, :without_profile, profile_image: nil))
      draft.approve!(review_token: draft.reload.review_token)
      other = create(:email, type_of: :onboarding_drip, drip_day: 1, onboarding_subforem_id: custom_onboarding_id)
      custom_email_day_1.update_column(:audience_segment_id, draft.id)

      worker.perform
      expect(CustomMailer).to have_received(:with).with(hash_including(email_id: other.id)).once
      expect(CustomMailer).not_to have_received(:with).with(hash_including(email_id: custom_email_day_1.id))
    end

    it "sends custom template to users with their own onboarding_subforem_id" do
      worker.perform
      expect(CustomMailer).to have_received(:with).with(
        expected_drip_args(drip_users[:day_1_custom], custom_email_day_1),
      ).once
    end

    it "uses the stubbed default_id grouping when Subforem.cached_default_id is stubbed" do
      # stubbed_default_id users should receive the nil template (first in default group)
      worker.perform
      expect(CustomMailer).to have_received(:with).with(
        expected_drip_args(drip_users[:day_1_stubbed], default_email_day_1),
      ).once
    end

    it "does not send emails to users registered outside the drip window" do
      worker.perform
      expect(CustomMailer).not_to have_received(:with).with(hash_including(user: drip_users[:day_1_out_of_window]))
      expect(CustomMailer).not_to have_received(:with).with(hash_including(user: drip_users[:day_2_out_of_window]))
    end

    it "does not send emails to users unsubscribed or recently emailed" do
      # Unsubscribed
      unsub = create(:user, :without_profile, :without_newsletters, profile_image: nil, registered_at: 24.5.hours.ago)
      # Recently emailed follows existing setup

      worker.perform
      expect(CustomMailer).not_to have_received(:with).with(hash_including(user: unsub))
      expect(CustomMailer).not_to have_received(:with).with(hash_including(user: drip_users[:recent_email]))
    end

    it "passes custom footer override settings to CustomMailer when template has them" do
      default_email_day_1.update!(
        override_footer_html: true,
        custom_footer_html: "<p>Drip footer</p>",
      )

      worker.perform
      expect(CustomMailer).to have_received(:with).with(
        hash_including(
          override_footer_html: true,
          custom_email_footer: "<p>Drip footer</p>",
        ),
      ).at_least(:once)
    end

    context "when Customer.io cutover is active" do
      before do
        allow(ForemInstance).to receive(:customerio_email_cutover?).and_return(true)
      end

      it "does not send any drip emails, even with a matching template and eligible user" do
        worker.perform

        expect(CustomMailer).not_to have_received(:with)
      end
    end

    context "when Customer.io cutover is not active" do
      before do
        allow(ForemInstance).to receive(:customerio_email_cutover?).and_return(false)
      end

      it "sends drip emails as before" do
        worker.perform

        expect(CustomMailer)
          .to have_received(:with).with(hash_including(subject: default_email_day_1.subject)).at_least(:once)
      end
    end
  end
end
