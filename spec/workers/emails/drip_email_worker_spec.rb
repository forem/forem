# spec/workers/emails/drip_email_worker_spec.rb
require "rails_helper"

RSpec.describe Emails::DripEmailWorker, type: :worker do
  let(:worker) { described_class.new }
  let(:mailer) { double }
  let(:message_delivery) { double }
  let(:custom_onboarding_id) { 42 }
  let(:stubbed_default_id) { 999 }

  before do
    allow(Subforem).to receive(:cached_default_id).and_return(stubbed_default_id)
    allow(CustomMailer).to receive(:with).and_return(mailer)
    allow(mailer).to receive(:custom_email).and_return(message_delivery)
    allow(message_delivery).to receive(:deliver_now)
    allow(FeatureFlag).to receive(:enabled?).with("onboarding_drip_emails").and_return(true)
  end

  include_examples "#enqueues_on_correct_queue", "medium_priority"

  describe "#perform" do
    let!(:default_email_day_1) do
      create(
        :email,
        type_of:               "onboarding_drip",
        drip_day:              1,
        subject:               "Default Day 1",
        body:                  "Default Content",
        onboarding_subforem_id: nil
      )
    end
    let!(:custom_email_day_1) do
      create(
        :email,
        type_of:               "onboarding_drip",
        drip_day:              1,
        subject:               "Custom Day 1",
        body:                  "Custom Content",
        onboarding_subforem_id: custom_onboarding_id
      )
    end
    let!(:default_email_day_2) do
      create(
        :email,
        type_of:               "onboarding_drip",
        drip_day:              2,
        subject:               "Default Day 2",
        body:                  "Default Content 2",
        onboarding_subforem_id: nil
      )
    end

    before do
      # Users for drip_day 1
      @user_day_1_in_window = create(
        :user,
        registered_at:         ((1 * 24) + 0.5).hours.ago,
        onboarding_subforem_id: nil
      )
      @user_day_1_custom   = create(
        :user,
        registered_at:         ((1 * 24) + 0.5).hours.ago,
        onboarding_subforem_id: custom_onboarding_id
      )
      @user_day_1_stubbed  = create(
        :user,
        registered_at:         ((1 * 24) + 0.5).hours.ago,
        onboarding_subforem_id: stubbed_default_id
      )
      @user_day_1_out_of_window = create(
        :user,
        registered_at:         ((1 * 24) + 2).hours.ago,
        onboarding_subforem_id: nil
      )

      # Users for drip_day 2
      @user_day_2_in_window = create(
        :user,
        registered_at:         ((2 * 24) + 0.5).hours.ago,
        onboarding_subforem_id: nil
      )
      @user_day_2_out_of_window = create(
        :user,
        registered_at:         ((2 * 24) + 2).hours.ago,
        onboarding_subforem_id: nil
      )

      # Email settings
      [@user_day_1_in_window, @user_day_1_custom, @user_day_1_stubbed,
       @user_day_1_out_of_window, @user_day_2_in_window, @user_day_2_out_of_window].each do |u|
        u.notification_setting.update!(email_newsletter: true)
      end

      # User who received an email in the last 12 hours
      @user_recent_email = create(
        :user,
        registered_at:         ((1 * 24) + 0.5).hours.ago,
        onboarding_subforem_id: nil
      )
      create(:email_message, user: @user_recent_email, sent_at: 11.hours.ago)
    end

    it "sends the default template to users with nil onboarding_subforem_id" do
      worker.perform
      expect(CustomMailer).to have_received(:with).with(
        hash_including(
          user:                 @user_day_1_in_window,
          subject:              default_email_day_1.subject,
          content:              default_email_day_1.body,
          type_of:              default_email_day_1.type_of,
          email_id:             default_email_day_1.id,
          from_name:            "Onboarding",
          override_footer_html: false,
          custom_email_footer:  nil,
        ),
      ).once
    end

    it "does not wrap email delivery in a synchronous_commit_off transaction" do
      expect(ApplicationRecord).not_to receive(:with_synchronous_commit_off)
      worker.perform
    end

    it "does not send a drip template to a draft or outside an approved manual audience" do
      draft = create(:audience_segment, review_state: :draft)
      recipient = create(:user, :with_newsletters, registered_at: 24.5.hours.ago)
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
      draft.segmented_users.create!(user: create(:user))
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
        hash_including(
          user:                 @user_day_1_custom,
          subject:              custom_email_day_1.subject,
          content:              custom_email_day_1.body,
          type_of:              custom_email_day_1.type_of,
          email_id:             custom_email_day_1.id,
          from_name:            "Onboarding",
          override_footer_html: false,
          custom_email_footer:  nil,
        ),
      ).once
    end

    it "uses the stubbed default_id grouping when Subforem.cached_default_id is stubbed" do
      # stubbed_default_id users should receive the nil template (first in default group)
      worker.perform
      expect(CustomMailer).to have_received(:with).with(
        hash_including(
          user:                 @user_day_1_stubbed,
          subject:              default_email_day_1.subject,
          content:              default_email_day_1.body,
          type_of:              default_email_day_1.type_of,
          email_id:             default_email_day_1.id,
          from_name:            "Onboarding",
          override_footer_html: false,
          custom_email_footer:  nil,
        ),
      ).once
    end

    it "does not send emails to users registered outside the drip window" do
      worker.perform
      expect(CustomMailer).not_to have_received(:with).with(hash_including(user: @user_day_1_out_of_window))
      expect(CustomMailer).not_to have_received(:with).with(hash_including(user: @user_day_2_out_of_window))
    end

    it "does not send emails to users unsubscribed or recently emailed" do
      # Unsubscribed
      unsub = create(:user, registered_at: ((1 * 24) + 0.5).hours.ago)
      unsub.notification_setting.update!(email_newsletter: false)
      # Recently emailed follows existing setup

      worker.perform
      expect(CustomMailer).not_to have_received(:with).with(hash_including(user: unsub))
      expect(CustomMailer).not_to have_received(:with).with(hash_including(user: @user_recent_email))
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
          custom_email_footer:  "<p>Drip footer</p>",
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
