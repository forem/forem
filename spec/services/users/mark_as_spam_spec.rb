require "rails_helper"

RSpec.describe Users::MarkAsSpam do
  let(:actor) { create(:user) }
  let(:target) { create(:user) }
  let(:listener) { :admin_api }

  before do
    Audit::Subscribe.listen listener
    actor.add_role(:single_resource_admin, UserModeration)
    SubPermissions.update_grant(
      user: actor,
      resource_type: "UserModeration",
      sub_permissions: SubPermissions.build(allow: ["mark_spam"]),
    )
  end

  after { Audit::Subscribe.forget listener }

  it "assigns the spam role, records note and audit log, and enqueues follow-up jobs", :aggregate_failures do
    allow(Notifications::RemoveBySpammerWorker).to receive(:perform_async)
    allow(Users::ResolveSpamReportsWorker).to receive(:perform_async)
    allow(Users::ConfirmFlagReactionsWorker).to receive(:perform_async)

    result = described_class.call(
      actor: actor,
      target_user: target,
      note: "Confirmed comment spam",
      audit_channel: :admin_api,
      enforce_rate_limit: true,
    )

    expect(result.status).to eq(:ok)
    expect(result.changed?).to be(true)
    expect(result.restricted?).to be(true)
    expect(target.reload.spam?).to be(true)
    expect(Note.last.reason).to eq("Spam")
    expect(Note.last.content).to eq("Confirmed comment spam")
    expect(AuditLog.last.data["action"]).to eq("api_user_spam")
    expect(AuditLog.last.data["target_user_id"]).to eq(target.id)
    expect(Notifications::RemoveBySpammerWorker).to have_received(:perform_async).with(target.id)
    expect(Users::ResolveSpamReportsWorker).to have_received(:perform_async).with(target.id)
    expect(Users::ConfirmFlagReactionsWorker).to have_received(:perform_async).with(target.id)
  end

  it "is idempotent when the target already has the spam role and skips rate-limit consumption",
     :aggregate_failures do
    target.add_role(:spam)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Settings::RateLimit).to receive(:api_user_spam_marking).and_return(0)

    expect do
      result = described_class.call(
        actor: actor,
        target_user: target,
        audit_channel: :admin_api,
        enforce_rate_limit: true,
      )
      expect(result.status).to eq(:ok)
      expect(result.changed?).to be(false)
    end.to not_change(Note, :count).and not_change(AuditLog, :count)
  end

  it "refuses protected targets for restricted callers without modifying roles or consuming quota",
     :aggregate_failures do
    mascot = create(:user)
    allow(Settings::General).to receive(:mascot_user_id).and_return(mascot.id)

    resource_admin = create(:user)
    resource_admin.add_role(:single_resource_admin, BadgeAchievement)

    protected_users = [
      actor,
      mascot,
      create(:user, :admin),
      create(:user, :super_admin),
      create(:user, :super_moderator),
      create(:user, :tech_admin),
      create(:user, :creator),
      create(:user, :support_admin),
      create(:user, :trusted),
      resource_admin,
    ]

    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Settings::RateLimit).to receive(:api_user_spam_marking).and_return(0)

    protected_users.each do |protected_user|
      expect do
        result = described_class.call(
          actor: actor,
          target_user: protected_user,
          audit_channel: :admin_api,
          enforce_rate_limit: true,
        )
        expect(result.status).to eq(:unprocessable_entity)
        expect(result.error).to eq(described_class::RESTRICTED_ERROR)
        expect(result.reason).to eq(:protected_target)
        expect(protected_user.reload.spam?).to be(false)
      end.to not_change(Note, :count).and not_change(AuditLog, :count)
    end
  end

  it "raises Pundit::NotAuthorizedError if the grant is revoked before the transaction lock" do
    actor.remove_role(:single_resource_admin, UserModeration)

    expect do
      described_class.call(actor: actor, target_user: target, audit_channel: :admin_api)
    end.to raise_error(Pundit::NotAuthorizedError)
    expect(target.reload.spam?).to be(false)
  end

  it "also refuses protected targets for unrestricted UserModeration single-resource admins" do
    unrestricted_mod = create(:user)
    unrestricted_mod.add_role(:single_resource_admin, UserModeration)
    admin_target = create(:user, :admin)

    result = described_class.call(actor: unrestricted_mod, target_user: admin_target, audit_channel: :admin_api)

    expect(result.status).to eq(:unprocessable_entity)
    expect(result.reason).to eq(:protected_target)
    expect(admin_target.reload.spam?).to be(false)
  end

  it "returns service_unavailable on partial post-commit failure and replays only pending cleanup on retry",
     :aggregate_failures do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Settings::RateLimit).to receive(:api_user_spam_marking).and_return(1)

    calls = 0
    allow(Notifications::RemoveBySpammerWorker).to receive(:perform_async) do
      calls += 1
      raise StandardError, "redis blip" if calls == 1
    end
    allow(Users::ResolveSpamReportsWorker).to receive(:perform_async)
    allow(Users::ConfirmFlagReactionsWorker).to receive(:perform_async)

    first_result = described_class.call(
      actor: actor,
      target_user: target,
      audit_channel: :admin_api,
      enforce_rate_limit: true,
    )

    expect(first_result.status).to eq(:service_unavailable)
    expect(first_result.changed?).to be(true)
    expect(first_result.reason).to eq(:post_commit_cleanup_failed)
    expect(target.reload.spam?).to be(true)
    expect(Users::ResolveSpamReportsWorker).to have_received(:perform_async).with(target.id).once
    expect(Users::ConfirmFlagReactionsWorker).to have_received(:perform_async).with(target.id).once

    expect do
      retry_result = described_class.call(
        actor: actor,
        target_user: target,
        audit_channel: :admin_api,
        enforce_rate_limit: true,
      )
      expect(retry_result.status).to eq(:ok)
      expect(retry_result.changed?).to be(false)
    end.to not_change(Note, :count).and not_change(AuditLog, :count)

    expect(Notifications::RemoveBySpammerWorker).to have_received(:perform_async).with(target.id).twice
    expect(Users::ResolveSpamReportsWorker).to have_received(:perform_async).with(target.id).once
    expect(Users::ConfirmFlagReactionsWorker).to have_received(:perform_async).with(target.id).once

    third_result = described_class.call(
      actor: actor,
      target_user: target,
      audit_channel: :admin_api,
      enforce_rate_limit: true,
    )
    expect(third_result.status).to eq(:ok)
    expect(Notifications::RemoveBySpammerWorker).to have_received(:perform_async).with(target.id).twice
  end
end
