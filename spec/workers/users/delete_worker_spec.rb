require "rails_helper"

RSpec.describe Users::DeleteWorker, type: :worker do
  let(:worker) { subject }

  def create(name, *traits, **options)
    if name == :user
      options[:profile_image] = nil unless options.key?(:profile_image)
    elsif name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  describe "#perform" do
    let(:user) { create(:user) }
    let(:delete) { Users::Delete }

    context "when user is found" do
      it "deletes the user, records GDPR erasure, emits user_gdpr_deleted, and enqueues the notification",
         :aggregate_failures do
        allow(delete).to receive(:call).and_call_original
        allow(Trackable::Registry).to receive(:active_names).and_return([:any])
        allow(Trackable::DispatchWorker).to receive(:perform_async)
        Settings::General.customerio_cdp_enabled = true
        FeatureFlag.enable(:dev_core_user_sync)

        expect do
          sidekiq_assert_enqueued_with(
            job: Users::SendAccountDeletedEmailWorker,
            args: [user.name, user.email, nil],
          ) do
            with_trackable_events { worker.perform(user.id) }
          end
        end.to change(GDPRDeleteRequest, :count).by(1)

        expect(delete).to have_received(:call).with(user)
        expect(User.exists?(id: user.id)).to be(false)

        gdpr_request = GDPRDeleteRequest.last
        expect(gdpr_request.user_id).to eq(user.id)
        expect(gdpr_request.email).to eq(user.email)
        expect(gdpr_request.username).to eq(user.username)
        expect(gdpr_request.name).to eq(user.name)

        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_gdpr_deleted", [user.id],
                hash_including("id" => user.id, "email" => user.email, "username" => user.username),
                anything)
      ensure
        FeatureFlag.remove(:dev_core_user_sync)
      end

      it "creates a gdpr-delete record and skips the notification for admin triggered deletion", :aggregate_failures do
        expect do
          sidekiq_assert_no_enqueued_jobs(only: Users::SendAccountDeletedEmailWorker) do
            worker.perform(user.id, true)
          end
        end.to change(GDPRDeleteRequest, :count).by(1)

        expect(User.exists?(id: user.id)).to be(false)
        gdpr_request = GDPRDeleteRequest.last
        expect(gdpr_request.user_id).to eq(user.id)
        expect(gdpr_request.email).to eq(user.email)
        expect(gdpr_request.username).to eq(user.username)
        expect(gdpr_request.name).to eq(user.name)
      end

      it "deletes users without an email without creating a gdpr-delete record or sending a notification",
         :aggregate_failures do
        user.update_columns(email: nil)

        expect do
          sidekiq_assert_no_enqueued_jobs(only: Users::SendAccountDeletedEmailWorker) do
            worker.perform(user.id)
          end
        end.not_to change(GDPRDeleteRequest, :count)

        expect(User.exists?(user.id)).to be(false)
      end

      it "passes on the Customer.io id captured before the user is destroyed" do
        omniauth_mock_mlh_payload
        create(:identity, provider: "mlh", user: user, uid: "core-99")

        sidekiq_assert_enqueued_with(job: Users::SendAccountDeletedEmailWorker,
                                     args: [user.name, user.email, "core-99"]) do
          worker.perform(user.id)
        end
      end

      # Merges delete the merged-away row through this worker, but nobody
      # requested erasure - the person's content moved to the kept account.
      it "deletes the user without GDPR record, Core erasure event, or email on non-GDPR (merge) deletions",
         :aggregate_failures do
        user_id = user.id
        allow(Trackable::Registry).to receive(:active_names).and_return([:any])
        allow(Trackable::DispatchWorker).to receive(:perform_async)
        Settings::General.customerio_cdp_enabled = true
        FeatureFlag.enable(:dev_core_user_sync)

        expect do
          sidekiq_assert_no_enqueued_jobs(only: Users::SendAccountDeletedEmailWorker) do
            with_trackable_events { worker.perform(user_id, true, "merge") }
          end
        end.not_to change(GDPRDeleteRequest, :count)

        expect(User.exists?(id: user_id)).to be(false)
        expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
          .with(anything, "user_gdpr_deleted", anything, anything, anything)
      ensure
        FeatureFlag.remove(:dev_core_user_sync)
      end
    end

    context "when the deletion fails" do
      before do
        allow(ForemStatsClient).to receive(:count)
        allow(delete).to receive(:call).and_raise(ActiveRecord::QueryCanceled, "statement timeout")
      end

      it "re-raises, records failure telemetry, and neither creates a gdpr-delete record nor notifies the user",
         :aggregate_failures do
        allow(Rails.error).to receive(:set_context).and_call_original

        expect do
          sidekiq_assert_no_enqueued_jobs(only: Users::SendAccountDeletedEmailWorker) do
            expect { worker.perform(user.id) }.to raise_error(ActiveRecord::QueryCanceled)
          end
        end.not_to change(GDPRDeleteRequest, :count)

        expect(ForemStatsClient).to have_received(:count)
          .with("users.delete", 1, tags: ["action:failed", "user_id:#{user.id}"])
        expect(Rails.error).to have_received(:set_context).with(user_id: user.id)
      end

      it "records the failure even when looking the user up fails" do
        missing_user_id = 42
        allow(User).to receive(:find_by).and_raise(ActiveRecord::ConnectionTimeoutError)

        expect { worker.perform(missing_user_id, true) }.to raise_error(ActiveRecord::ConnectionTimeoutError)
        expect(ForemStatsClient).to have_received(:count)
          .with("users.delete", 1, tags: ["action:failed", "user_id:#{missing_user_id}"])
      end
    end

    it "finishes the deletion when a failed attempt is retried", :aggregate_failures do
      article = create(:article, user: user)
      allow(Users::DeletePodcasts).to receive(:call).and_raise(ActiveRecord::QueryCanceled)

      expect { worker.perform(user.id, true) }.to raise_error(ActiveRecord::QueryCanceled)
      expect(User.exists?(user.id)).to be(true)
      expect(Article.exists?(article.id)).to be(false)

      allow(Users::DeletePodcasts).to receive(:call).and_call_original

      expect do
        worker.perform(user.id, true)
      end.to change(GDPRDeleteRequest, :count).by(1)
      expect(User.exists?(user.id)).to be(false)
    end

    describe "steps that follow the destroy" do
      it "keeps the user when the gdpr-delete record can't be created, so the retry creates it" do
        allow(GDPRDeleteRequest).to receive(:create!).and_raise(ActiveRecord::QueryCanceled)

        expect { worker.perform(user.id, true) }.to raise_error(ActiveRecord::QueryCanceled)
        expect(User.exists?(user.id)).to be(true)

        allow(GDPRDeleteRequest).to receive(:create!).and_call_original
        expect { worker.perform(user.id, true) }.to change(GDPRDeleteRequest, :count).by(1)
        expect(User.exists?(user.id)).to be(false)
      end

      it "keeps the user when the Core sync event can't be enqueued, so the retry sends it" do
        user_id = user.id
        allow(Trackable::Registry).to receive(:active_names).and_return([:any])
        allow(Trackable::DispatchWorker).to receive(:perform_async).and_raise(Redis::CannotConnectError)
        Settings::General.customerio_cdp_enabled = true
        FeatureFlag.enable(:dev_core_user_sync)

        with_trackable_events do
          expect { worker.perform(user_id, true) }.to raise_error(Redis::CannotConnectError)
        end
        expect(User.exists?(user_id)).to be(true)
        expect(GDPRDeleteRequest.where(user_id: user_id)).to be_empty

        allow(Trackable::DispatchWorker).to receive(:perform_async)
        with_trackable_events { worker.perform(user_id, true) }

        # the failed attempt and the retry
        expect(Trackable::DispatchWorker).to have_received(:perform_async)
          .with(anything, "user_gdpr_deleted", [user_id], anything, anything).twice
        expect(User.exists?(user_id)).to be(false)
      ensure
        FeatureFlag.remove(:dev_core_user_sync)
      end

      it "keeps the user when the notification can't be enqueued, so the retry sends it" do
        allow(Users::SendAccountDeletedEmailWorker).to receive(:perform_async).and_raise(Redis::CannotConnectError)

        expect { worker.perform(user.id) }.to raise_error(Redis::CannotConnectError)
        expect(User.exists?(user.id)).to be(true)

        allow(Users::SendAccountDeletedEmailWorker).to receive(:perform_async).and_call_original
        sidekiq_assert_enqueued_with(job: Users::SendAccountDeletedEmailWorker, args: [user.name, user.email, nil]) do
          worker.perform(user.id)
        end
        expect(User.exists?(user.id)).to be(false)
      end
    end

    it "is retried by Sidekiq" do
      expect(described_class.get_sidekiq_options["retry"]).to eq(10)
    end

    context "when user is not found" do
      it "does not fail, create a gdpr-delete record, or enqueue a notification", :aggregate_failures do
        expect do
          sidekiq_assert_no_enqueued_jobs(only: Users::SendAccountDeletedEmailWorker) do
            worker.perform(-1)
          end
        end.not_to change(GDPRDeleteRequest, :count)
      end
    end
  end
end
