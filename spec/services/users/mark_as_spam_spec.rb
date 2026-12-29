require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::MarkAsSpam do
  let_it_be(:actor, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil).tap do |user|
      user.add_role(:single_resource_admin, UserModeration)
      SubPermissions.update_grant(
        user: user,
        resource_type: "UserModeration",
        sub_permissions: SubPermissions.build(allow: ["mark_spam"]),
      )
    end
  end
  let_it_be(:unrestricted_mod, refind: true) do
    create(:user, :without_profile, profile_image: nil).tap do |user|
      user.add_role(:single_resource_admin, UserModeration)
    end
  end
  let_it_be(:admin_actor, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:target, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:second_target, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:listener) { :admin_api }

  before do
    Audit::Subscribe.listen listener
  end

  after { Audit::Subscribe.forget listener }

  it "assigns the spam role, records delegated note and audit log, and skips domain escalation", :aggregate_failures do
    allow(Notifications::RemoveBySpammerWorker).to receive(:perform_async)
    allow(Users::ResolveSpamReportsWorker).to receive(:perform_async)
    allow(Users::ConfirmFlagReactionsWorker).to receive(:perform_async)
    allow(Spam::DomainDetectorWorker).to receive(:perform_async)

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
    expect(Note.last.reason).to eq(described_class::DELEGATED_NOTE_REASON)
    expect(Note.last.content).to eq("Confirmed comment spam")
    expect(AuditLog.last.data["action"]).to eq("api_user_spam")
    expect(AuditLog.last.data["target_user_id"]).to eq(target.id)
    expect(AuditLog.last.data["delegated"]).to be(true)
    expect(Notifications::RemoveBySpammerWorker).to have_received(:perform_async).with(target.id)
    expect(Users::ResolveSpamReportsWorker).to have_received(:perform_async).with(target.id)
    expect(Users::ConfirmFlagReactionsWorker).to have_received(:perform_async).with(target.id)
    expect(Spam::DomainDetectorWorker).not_to have_received(:perform_async)
  end

  it "skips remove_privileges for both restricted and unrestricted UserModeration grants, but runs it for admins",
     :aggregate_failures do
    [
      [actor, target],
      [unrestricted_mod, second_target],
    ].each do |delegated_actor, ordinary_target|
      manager_double = instance_double(Moderator::ManageActivityAndRoles, create_note: true, remove_privileges: true)
      allow(Moderator::ManageActivityAndRoles).to receive(:new).and_return(manager_double)

      result = described_class.call(actor: delegated_actor, target_user: ordinary_target, audit_channel: :admin_api)
      expect(result.status).to eq(:ok)
      expect(result.elevated?).to be(false)
      expect(manager_double).not_to have_received(:remove_privileges)
      expect(AuditLog.last.data["delegated"]).to be(true)
    end

    elevated_target = create(:user, :without_profile, profile_image: nil)
    elevated_manager = instance_double(Moderator::ManageActivityAndRoles, create_note: true, remove_privileges: true)
    allow(Moderator::ManageActivityAndRoles).to receive(:new).and_return(elevated_manager)

    result = described_class.call(actor: admin_actor, target_user: elevated_target, audit_channel: :admin_api)
    expect(result.status).to eq(:ok)
    expect(result.elevated?).to be(true)
    expect(elevated_manager).to have_received(:remove_privileges).once
    expect(AuditLog.last.data["delegated"]).to be_nil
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
    allow(Settings::General).to receive(:mascot_user_id).and_return(second_target.id)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Settings::RateLimit).to receive(:api_user_spam_marking).and_return(0)

    expect_protected = lambda do |protected_user|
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

    [actor, second_target].each(&expect_protected)

    [
      [:admin],
      [:super_admin],
      [:super_moderator],
      [:tech_admin],
      %i[super_admin creator],
      [:support_admin],
      [:trusted],
      [:single_resource_admin, BadgeAchievement],
    ].each do |role_args|
      target.roles.clear
      if role_args.last.is_a?(Class)
        target.add_role(*role_args)
      else
        role_args.each { |role| target.add_role(role) }
      end
      expect_protected.call(target)
    end
  end

  it "protects configured mascot accounts across subforems for both restricted and unrestricted grants",
     :aggregate_failures do
    first_subforem = create(:subforem)
    second_subforem = create(:subforem)
    Settings::General.create!(var: "mascot_user_id", value: target.id, subforem_id: first_subforem.id)
    Settings::General.create!(var: "mascot_user_id", value: second_target.id, subforem_id: second_subforem.id)

    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Settings::RateLimit).to receive(:api_user_spam_marking).and_return(0)

    [actor, unrestricted_mod].each do |grant_actor|
      [
        [first_subforem.id, second_target],
        [second_subforem.id, target],
      ].each do |request_subforem_id, other_mascot|
        RequestStore.store[:subforem_id] = request_subforem_id
        expect do
          result = described_class.call(
            actor: grant_actor,
            target_user: other_mascot,
            audit_channel: :admin_api,
            enforce_rate_limit: true,
          )
          expect(result.status).to eq(:unprocessable_entity)
          expect(result.reason).to eq(:protected_target)
          expect(other_mascot.reload.spam?).to be(false)
        end.to not_change(Note, :count).and not_change(AuditLog, :count)
      end
    end
  ensure
    RequestStore.store[:subforem_id] = nil
  end

  it "raises Pundit::NotAuthorizedError if the grant is revoked before the transaction lock" do
    actor.remove_role(:single_resource_admin, UserModeration)

    expect do
      described_class.call(actor: actor, target_user: target, audit_channel: :admin_api)
    end.to raise_error(Pundit::NotAuthorizedError)
    expect(target.reload.spam?).to be(false)
  end

  it "also refuses protected targets for unrestricted UserModeration single-resource admins" do
    result = described_class.call(actor: unrestricted_mod, target_user: admin_actor, audit_channel: :admin_api)

    expect(result.status).to eq(:unprocessable_entity)
    expect(result.reason).to eq(:protected_target)
    expect(admin_actor.reload.spam?).to be(false)
  end

  it "defers spam tracking and article scoring until commit and emits nothing on rollback", :aggregate_failures do
    article = create(:article, user: target, published: true, with_tags: false, with_main_image: false)
    allow(Settings::General).to receive(:customerio_cdp_enabled).and_return(true)
    FeatureFlag.enable(:dev_core_user_sync, FeatureFlag::Actor[target])
    allow(Trackable::Registry).to receive(:active_names).and_return([:any])
    allow(Trackable::DispatchWorker).to receive(:perform_async)
    allow(Articles::ScoreCalcWorker).to receive(:perform_async)

    with_trackable_events do
      allow(Audit::Logger).to receive(:log).and_raise(StandardError, "audit write failed")
      expect do
        described_class.call(actor: actor, target_user: target, audit_channel: :admin_api)
      end.to raise_error(StandardError, "audit write failed")
      expect(target.reload.spam?).to be(false)
      expect(Trackable::DispatchWorker).not_to have_received(:perform_async)
        .with(anything, "user_spam_flagged", anything, anything, anything)
      expect(Articles::ScoreCalcWorker).not_to have_received(:perform_async)

      allow(Audit::Logger).to receive(:log).and_call_original
      result = described_class.call(actor: actor, target_user: target, audit_channel: :admin_api)
      expect(result.status).to eq(:ok)
      expect(target.reload.spam?).to be(true)
      expect(Trackable::DispatchWorker).to have_received(:perform_async)
        .with(anything, "user_spam_flagged", [target.id], anything, anything).once
      expect(Articles::ScoreCalcWorker).to have_received(:perform_async).with(article.id).once
    end
  ensure
    FeatureFlag.disable(:dev_core_user_sync)
  end

  it "does not swallow post-commit worker errors" do
    allow(Notifications::RemoveBySpammerWorker).to receive(:perform_async).and_raise(StandardError, "redis blip")

    expect do
      described_class.call(actor: actor, target_user: target, audit_channel: :admin_api)
    end.to raise_error(StandardError, "redis blip")
    expect(target.reload.spam?).to be(true)
  end
end
