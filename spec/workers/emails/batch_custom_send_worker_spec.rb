require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Emails::BatchCustomSendWorker, type: :worker do
  describe "#perform" do
    let_it_be(:user, refind: true) do
      RequestStore.clear!
      create(:user, :without_profile, profile_image: nil)
    end
    let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:email_record, refind: true) { create(:email) }

    let(:worker) { described_class.new }
    let(:user_ids) { [user.id, user2.id] }
    let(:subject_line) { "Regular Subject" }
    let(:content) { "Email body content" }
    let(:type_of) { "newsletter" }
    let(:email_id) { email_record.id }
    let(:message_delivery) { instance_double(ActionMailer::MessageDelivery, deliver_now: true) }
    let(:mailer) { instance_double(CustomMailer, custom_email: message_delivery) }

    before do
      allow(CustomMailer).to receive(:with).and_return(mailer)
      allow(Rails.logger).to receive(:error)
    end

    context "when Customer.io email cutover is active" do
      before do
        allow(ForemInstance).to receive(:customerio_email_cutover?).and_return(true)
      end

      it "does not send any emails and no-ops" do
        worker.perform(user_ids, subject_line, content, type_of, email_id)
        expect(CustomMailer).not_to have_received(:with)
      end
    end

    it "does not deliver a queued batch for an email with a draft segment" do
      draft = create(:audience_segment, review_state: :draft)
      email_record.update_column(:audience_segment_id, draft.id)

      worker.perform(user_ids, subject_line, content, type_of, email_id)
      expect(CustomMailer).not_to have_received(:with)
    end

    # The cutover guard above is global, but the flag rolls out per actor: the
    # enabled cohort already gets the broadcast from Customer.io, so sending it
    # from here too would double-send to exactly those people.
    context "when some recipients have the Customer.io delivery flag enabled" do
      before do
        allow(ForemInstance).to receive(:customerio_enabled?).and_return(true)
        allow(FeatureFlag).to receive(:enabled_for_user?)
          .with(Deliverable::CUSTOMERIO_FLAG, anything).and_return(false)
        allow(FeatureFlag).to receive(:enabled_for_user?)
          .with(Deliverable::CUSTOMERIO_FLAG, having_attributes(id: user.id)).and_return(true)
      end

      it "skips them and still sends to everyone else" do
        worker.perform(user_ids, subject_line, content, type_of, email_id)

        expect(CustomMailer).to have_received(:with).once
        expect(CustomMailer).to have_received(:with).with(hash_including(user: user2))
      end

      it "still sends test emails so admins can preview during the rollout" do
        worker.perform(user_ids, "[TEST] Subject", content, type_of, email_id)

        expect(CustomMailer).to have_received(:with).twice
      end
    end

    # Rollout window: Customer.io does not own the campaign yet, so skipping the
    # cohort would drop the broadcast rather than avoid a duplicate.
    context "when the broadcast passthrough flag is enabled" do
      before do
        allow(ForemInstance).to receive_messages(
          customerio_enabled?: true, customerio_broadcast_passthrough?: true,
        )
        allow(FeatureFlag).to receive(:enabled_for_user?)
          .with(Deliverable::CUSTOMERIO_FLAG, anything).and_return(true)
      end

      it "sends to flag-enabled recipients instead of skipping them" do
        worker.perform(user_ids, subject_line, content, type_of, email_id)

        expect(CustomMailer).to have_received(:with).twice
      end

      it "does not consult the delivery flag at all" do
        worker.perform(user_ids, subject_line, content, type_of, email_id)

        expect(FeatureFlag).not_to have_received(:enabled_for_user?)
      end
    end

    context "when Customer.io is not configured" do
      before { allow(ForemInstance).to receive(:customerio_enabled?).and_return(false) }

      it "does not consult the flag at all" do
        allow(FeatureFlag).to receive(:enabled_for_user?)

        worker.perform(user_ids, subject_line, content, type_of, email_id)

        expect(FeatureFlag).not_to have_received(:enabled_for_user?)
        expect(CustomMailer).to have_received(:with).twice
      end
    end

    context "when testing the async call" do
      it "queues the job with the correct arguments regardless of user ID order" do
        # Stub the class method perform_async
        allow(described_class).to receive(:perform_async)
          .with(match_array(user_ids), subject_line, content, type_of, email_id)
        described_class.perform_async(user_ids, subject_line, content, type_of, email_id)
        expect(described_class).to have_received(:perform_async)
          .with(match_array(user_ids), subject_line, content, type_of, email_id)
      end
    end

    context "when from_name is passed" do
      it "passes from_name through to CustomMailer" do
        worker.perform(user_ids, subject_line, content, type_of, email_id, "Newsletter")
        expect(CustomMailer).to have_received(:with).with(
          hash_including(from_name: "Newsletter"),
        ).twice
      end
    end

    context "when from_name is nil (backward compatibility)" do
      it "passes nil from_name to CustomMailer" do
        worker.perform(user_ids, subject_line, content, type_of, email_id)
        expect(CustomMailer).to have_received(:with).with(
          hash_including(from_name: nil),
        ).twice
      end
    end

    context "when the users exist" do
      it "sends an email to each user" do
        worker.perform(user_ids, subject_line, content, type_of, email_id)
        expect(CustomMailer).to have_received(:with).twice
      end

      it "does not wrap email delivery in a synchronous_commit_off transaction" do
        allow(ApplicationRecord).to receive(:with_synchronous_commit_off)
        worker.perform(user_ids, subject_line, content, type_of, email_id)
        expect(ApplicationRecord).not_to have_received(:with_synchronous_commit_off)
      end

      it "logs an error and continues if one user raises an exception", :aggregate_failures do
        allow(CustomMailer).to receive(:with).with(hash_including(user: user2)).and_raise(StandardError.new("Boom!"))

        worker.perform([user2.id, user.id], subject_line, content, type_of, email_id)
        expect(message_delivery).to have_received(:deliver_now).once
        expect(Rails.logger).to have_received(:error).with(/Error sending email to user with id: #{user2.id}.*/)
      end
    end

    context "when a user does not exist" do
      let(:user_ids) { [999_999] } # Some non-existent ID

      it "skips sending any emails" do
        worker.perform(user_ids, subject_line, content, type_of, email_id)
        expect(CustomMailer).not_to have_received(:with)
      end
    end

    context "when subject starts with [TEST]" do
      let(:subject_line) { "[TEST] Subject" }

      it "sends the email regardless of prior email history" do
        user.email_messages.create!(
          email_id: email_id,
          subject: "Older subject",
        )

        worker.perform([user.id], subject_line, content, type_of, email_id)
        expect(CustomMailer).to have_received(:with).once
      end
    end

    # rubocop:disable RSpec/NestedGroups
    context "when subject does NOT start with [TEST]" do
      let(:subject_line) { "Live Subject" }

      context "when the user has no email messages" do
        it "checks for last email subject and finds none, so sends the email" do
          worker.perform([user.id], subject_line, content, type_of, email_id)
          expect(CustomMailer).to have_received(:with).once
        end
      end

      context "when the user has a last email message with [TEST]" do
        before do
          user.email_messages.create!(
            email_id: email_id,
            subject: "[TEST] Old subject",
          )
        end

        it "sends a new email if the most recent subject started with [TEST]" do
          worker.perform([user.id], subject_line, content, type_of, email_id)
          expect(CustomMailer).to have_received(:with).once
        end
      end

      context "when the user has a last email message WITHOUT [TEST]" do
        before do
          user.email_messages.create!(
            email_id: email_id,
            subject: "Prior production subject",
          )
        end

        it "skips sending a new email if last email subject does not start with [TEST]" do
          worker.perform([user.id], subject_line, content, type_of, email_id)
          expect(CustomMailer).not_to have_received(:with)
        end
      end

      context "when multiple email messages exist for the same email_id" do
        before do
          # Create multiple email messages - the most recent one should be checked
          user.email_messages.create!(
            email_id: email_id,
            subject: "[TEST] Old test subject",
          )
          user.email_messages.create!(
            email_id: email_id,
            subject: "Most recent production subject",
          )
        end

        it "checks the most recent email message (by id) and skips if it doesn't start with [TEST]" do
          worker.perform([user.id], subject_line, content, type_of, email_id)
          expect(CustomMailer).not_to have_received(:with)
        end
      end

      context "when multiple email messages exist and most recent is [TEST]" do
        before do
          # Create multiple email messages - the most recent one should be checked
          user.email_messages.create!(
            email_id: email_id,
            subject: "Old production subject",
          )
          user.email_messages.create!(
            email_id: email_id,
            subject: "[TEST] Most recent test subject",
          )
        end

        it "checks the most recent email message and sends if it starts with [TEST]" do
          worker.perform([user.id], subject_line, content, type_of, email_id)
          expect(CustomMailer).to have_received(:with).once
        end
      end
    end
    # rubocop:enable RSpec/NestedGroups

    context "when email record has footer override settings" do
      let(:email_with_override) do
        create(:email, override_footer_html: true, custom_footer_html: "<p>Batch custom footer</p>")
      end

      it "passes override_footer_html and custom_email_footer to CustomMailer" do
        worker.perform([user.id], subject_line, content, type_of, email_with_override.id)

        expect(CustomMailer).to have_received(:with).with(
          hash_including(
            override_footer_html: true,
            custom_email_footer: "<p>Batch custom footer</p>",
          ),
        )
      end
    end
  end
end
