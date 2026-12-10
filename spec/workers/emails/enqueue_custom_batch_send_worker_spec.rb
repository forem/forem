# spec/workers/emails/enqueue_custom_batch_send_worker_spec.rb
require "rails_helper"

RSpec.describe Emails::EnqueueCustomBatchSendWorker, type: :worker do
  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if name == :user

    super
  end

  describe "#perform" do
    let(:email) { create(:email, subject: "Subject", body: "Body", type_of: "newsletter", status: "active") }

    before do
      allow(Emails::BatchCustomSendWorker).to receive(:perform_async).and_return(true)
    end

    context "when Customer.io email cutover is active" do
      before do
        allow(ForemInstance).to receive(:customerio_email_cutover?).and_return(true)
        allow(Email).to receive(:find_by)
      end

      it "does not process the email or enqueue any BatchCustomSendWorker jobs" do
        described_class.new.perform(build_stubbed(:email).id)
        expect(Email).not_to have_received(:find_by)
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async)
      end
    end

    context "when email has an audience segment" do
      let!(:user_in_segment) { create(:user, :with_newsletters) }
      let!(:user_outside_segment) { create(:user, :with_newsletters) }
      let!(:audience_segment) do
        create(:audience_segment).tap do |segment|
          segment.segmented_users.create!(user: user_in_segment)
        end
      end
      let!(:email) { create(:email, subject: "Segmented", audience_segment: audience_segment) }

      it "enqueues nothing for a draft and only its members after approval" do
        draft = create(:audience_segment, review_state: :draft)
        draft.segmented_users.create!(user: user_in_segment)
        email.update_column(:audience_segment_id, draft.id)

        described_class.new.perform(email.id)
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async)

        draft.approve!(review_token: draft.reload.review_token)
        described_class.new.perform(email.id)
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).once
          .with([user_in_segment.id], email.subject, email.body, email.type_of, email.id,
                email.default_from_name_based_on_type)
      end

      it "uses the segment scope and enqueues BatchCustomSendWorker for those users" do
        described_class.new.perform(email.id)
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          [user_in_segment.id],
          email.subject,
          email.body,
          email.type_of,
          email.id,
          email.default_from_name_based_on_type,
        )
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async).with(
          [user_outside_segment.id],
          anything,
          anything,
          anything,
          anything,
          anything,
        )
      end
    end

    context "when email has an automatic audience segment" do
      let!(:trusted_user) { create(:user, :with_newsletters).tap { |u| u.add_role(:trusted) } }
      let!(:untrusted_user) { create(:user, :with_newsletters) }
      let!(:audience_segment) { create(:audience_segment, type_of: :trusted) }
      let!(:email) { create(:email, subject: "Trusted Segment", audience_segment: audience_segment) }

      it "uses all_users_in_segment and enqueues BatchCustomSendWorker only for matching users" do
        described_class.new.perform(email.id)
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          [trusted_user.id],
          email.subject,
          email.body,
          email.type_of,
          email.id,
          email.default_from_name_based_on_type,
        )
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async).with(
          include(untrusted_user.id),
          anything,
          anything,
          anything,
          anything,
          anything,
        )
      end
    end

    context "when email does not have an audience segment" do
      let(:email) { create(:email, audience_segment: nil) }
      let!(:user_with_notifications) { create(:user, :with_newsletters) }
      let!(:user_without_notifications) { create(:user, :without_newsletters) }

      it "uses the default scope and enqueues BatchCustomSendWorker only for users with newsletters enabled" do
        described_class.new.perform(email.id)
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          [user_with_notifications.id],
          email.subject,
          email.body,
          email.type_of,
          email.id,
          email.default_from_name_based_on_type,
        )
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async).with(
          include(user_without_notifications.id),
          anything,
          anything,
          anything,
          anything,
          anything,
        )
      end
    end

    context "when email has user_query" do
      let!(:recent_user) { create(:user, :with_newsletters) }
      let!(:old_user) { create(:user, :with_newsletters) }
      let!(:user_query) do
        create(
          :user_query,
          name: "Test Query #{SecureRandom.hex(4)}",
          query: "SELECT id FROM users WHERE id = #{recent_user.id}",
          created_by: recent_user,
        )
      end
      let!(:email) { create(:email, user_query: user_query) }

      it "includes users matching the user query" do
        described_class.new.perform(email.id)

        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          [recent_user.id],
          email.subject,
          email.body,
          email.type_of,
          email.id,
          email.default_from_name_based_on_type,
        )
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async).with(
          include(old_user.id),
          anything,
          anything,
          anything,
          anything,
          anything,
        )
      end
    end

    context "when email has an event target" do
      let!(:event) { create(:event) }
      let!(:signed_up_user) { create(:user, :with_newsletters) }
      let!(:non_signed_up_user) { create(:user, :with_newsletters) }
      let!(:email) { create(:email, subject: "Event Email", event: event) }

      before do
        create(:event_signup, event: event, user: signed_up_user)
      end

      it "enqueues BatchCustomSendWorker for users who signed up for the event" do
        described_class.new.perform(email.id)
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          [signed_up_user.id],
          email.subject,
          email.body,
          email.type_of,
          email.id,
          email.default_from_name_based_on_type,
        )
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async).with(
          include(non_signed_up_user.id),
          anything,
          anything,
          anything,
          anything,
          anything,
        )
      end
    end

    context "when there are more users than BATCH_SIZE" do
      before do
        stub_const("#{described_class}::BATCH_SIZE", 2)
        create_list(:user, 3, :with_newsletters)
      end

      it "sends multiple batches to BatchCustomSendWorker" do
        described_class.new.perform(email.id)

        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).twice
      end
    end

    context "when no users match the scope" do
      it "does not enqueue any jobs" do
        described_class.new.perform(email.id)
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async)
      end
    end

    context "when in non-production environment" do
      it "uses BATCH_SIZE = 10" do
        allow(Rails.env).to receive(:production?).and_return(false)
        expect(described_class::BATCH_SIZE).to eq(10)
      end
    end

    context "when users are suspended or spam" do
      let!(:user_suspended) do
        create(:user, :with_newsletters).tap { |u| u.add_role(:suspended) }
      end
      let!(:user_spam) do
        create(:user, :with_newsletters).tap { |u| u.add_role(:spam) }
      end
      let!(:user_regular) { create(:user, :with_newsletters) }

      it "excludes those users from the scope" do
        described_class.new.perform(email.id)

        # The only user who should be enqueued is user_regular
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          [user_regular.id],
          email.subject,
          email.body,
          email.type_of,
          email.id,
          email.default_from_name_based_on_type,
        )

        # Check that suspended or spam users were not passed
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async).with(
          include(user_suspended.id), anything, anything, anything, anything, anything
        )
        expect(Emails::BatchCustomSendWorker).not_to have_received(:perform_async).with(
          include(user_spam.id), anything, anything, anything, anything, anything
        )
      end
    end

    context "with ID range filtering" do
      let!(:users) { create_list(:user, 3, :with_newsletters).sort_by(&:id) }
      let(:user_ids) { users.map(&:id) }

      it "filters standard scope and custom query results by min_id and max_id", :aggregate_failures do
        described_class.new.perform(email.id, user_ids[1])
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          contain_exactly(user_ids[1], user_ids[2]),
          anything, anything, anything, anything, anything
        )

        described_class.new.perform(email.id, nil, user_ids[1])
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          contain_exactly(user_ids[0], user_ids[1]),
          anything, anything, anything, anything, anything
        )

        described_class.new.perform(email.id, user_ids[1], user_ids[1])
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          [user_ids[1]],
          anything, anything, anything, anything, anything
        )

        user_query = create(:user_query, query: "SELECT id FROM users", created_by: users.first)
        email_with_query = create(:email, user_query: user_query)

        mock_executor = instance_double(UserQueryExecutor)
        allow(UserQueryExecutor).to receive(:new).and_return(mock_executor)
        allow(mock_executor).to receive(:each_id_batch).and_yield(user_ids)

        described_class.new.perform(email_with_query.id, user_ids[1], user_ids[1])
        expect(Emails::BatchCustomSendWorker).to have_received(:perform_async).with(
          [user_ids[1]],
          email_with_query.subject,
          email_with_query.body,
          email_with_query.type_of,
          email_with_query.id,
          email_with_query.default_from_name_based_on_type,
        )
      end
    end
  end
end
