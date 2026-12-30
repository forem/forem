require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Organizations::DeleteWorker, type: :worker do
  let(:worker) { subject }

  describe "#perform" do
    let_it_be(:org, refind: true) do
      RequestStore.clear!
      create(:organization)
    end
    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let(:delete) { Organizations::Delete }
    let(:mailer_class) { NotifyMailer }
    let(:mailer) { double }
    let(:message_delivery) { double }
    let(:update_and_notify_user) { true }

    context "when org and user are found" do
      it "destroys the org" do
        worker.perform(org.id, user.id, update_and_notify_user)
        expect(Organization.exists?(id: org.id)).to be(false)
      end

      it "calls the service" do
        allow(delete).to receive(:call)
        worker.perform(org.id, user.id, update_and_notify_user)
        expect(delete).to have_received(:call).with(org)
      end

      it "creates an audit_log record" do
        expect do
          worker.perform(org.id, user.id, update_and_notify_user)
        end.to change(AuditLog, :count).by(1)
      end

      it "creates a correct AuditLog record" do
        worker.perform(org.id, user.id, update_and_notify_user)
        audit_log = AuditLog.find_by(category: "user.organization.delete", slug: "organization_delete",
                                     user_id: user.id)
        expect(audit_log).to be_present
        expect(audit_log.data["organization_id"]).to eq(org.id)
        expect(audit_log.data["organization_slug"]).to eq(org.slug)
      end

      # rubocop:disable RSpec/NestedGroups
      context "when update_and_notify_user is true" do
        it "touches the user" do
          allow(User).to receive(:find_by) { user }
          allow(user).to receive(:touch)
          worker.perform(org.id, user.id, update_and_notify_user)
          expect(user).to have_received(:touch).with(:organization_info_updated_at)
        end

        it "busts user's cache" do
          bust_cache = EdgeCache::BustUser
          allow(bust_cache).to receive(:call)
          worker.perform(org.id, user.id, update_and_notify_user)
          expect(bust_cache).to have_received(:call).with(user)
        end

        it "sends the notification" do
          allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
          expect do
            worker.perform(org.id, user.id, update_and_notify_user)
          end.to change(ActionMailer::Base.deliveries, :count).by(1)
        end

        it "sends the correct notification" do
          allow(mailer_class).to receive(:with).and_return(mailer)
          allow(mailer).to receive(:organization_deleted_email).and_return(message_delivery)
          allow(message_delivery).to receive(:deliver_now)

          worker.perform(org.id, user.id, update_and_notify_user)

          expect(mailer_class).to have_received(:with).with(org_name: org.name, name: user.name, email: user.email)
          expect(mailer).to have_received(:organization_deleted_email)
          expect(message_delivery).to have_received(:deliver_now)
        end
      end
      # rubocop:enable RSpec/NestedGroups
    end

    context "when organization destruction is blocked by dependent records" do
      before { Credit.add_to(org, 1) }

      it "records and reports the failure without creating an audit log or re-raising" do
        allow(ForemStatsClient).to receive(:count)
        allow(Rails.error).to receive(:report)
        allow(Rails.logger).to receive(:error)

        expect do
          worker.perform(org.id, user.id, false)
        end.not_to change(AuditLog, :count)

        expect(Organization.exists?(id: org.id)).to be(true)
        expect(ForemStatsClient).to have_received(:count).with(
          "organizations.delete", 1,
          tags: ["action:failed", "organization_id:#{org.id}", "user_id:#{user.id}"]
        )
        expect(Rails.error).to have_received(:report).with(
          an_instance_of(ActiveRecord::RecordNotDestroyed),
          context: { organization_id: org.id, user_id: user.id },
        )
        expect(Rails.logger).to have_received(:error).with(include("organization_id=#{org.id}"))
      end
    end

    context "when a transient error occurs" do
      before do
        allow(delete).to receive(:call).and_raise(ActiveRecord::QueryCanceled, "statement timeout")
      end

      it "records failure metrics and re-raises so Sidekiq retries" do
        allow(ForemStatsClient).to receive(:count)
        allow(Rails.error).to receive(:set_context)
        allow(Rails.logger).to receive(:error)

        expect do
          worker.perform(org.id, user.id, false)
        end.to raise_error(ActiveRecord::QueryCanceled)

        expect(AuditLog.where(slug: "organization_delete")).to be_empty
        expect(ForemStatsClient).to have_received(:count).with(
          "organizations.delete", 1,
          tags: ["action:failed", "organization_id:#{org.id}", "user_id:#{user.id}"]
        )
        expect(Rails.error).to have_received(:set_context).with(organization_id: org.id, user_id: user.id)
        expect(Rails.logger).to have_received(:error).with(include("ActiveRecord::QueryCanceled"))
      end
    end

    context "when an org or a user is not found" do
      it "doesn't fail" do
        worker.perform(-1, -1, update_and_notify_user)
      end

      it "doesn't call org delete when a user was not found" do
        allow(delete).to receive(:call)
        worker.perform(org.id, -1, update_and_notify_user)
        expect(delete).not_to have_received(:call)
      end

      it "doesn't call org delete when an org was not found" do
        allow(delete).to receive(:call)
        worker.perform(-1, org.id, update_and_notify_user)
        expect(delete).not_to have_received(:call)
      end
    end
  end
end
