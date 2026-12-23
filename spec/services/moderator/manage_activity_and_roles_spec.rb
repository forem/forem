require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Moderator::ManageActivityAndRoles, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:mailer_delivery) { instance_double(ActionMailer::MessageDelivery, deliver_now: true) }
  let(:notify_mailer) do
    instance_double(
      NotifyMailer,
      trusted_role_email: mailer_delivery,
      base_subscriber_role_email: mailer_delivery,
    )
  end

  before do
    allow(NotifyMailer).to receive(:with).and_return(notify_mailer)
  end

  def manage_roles_for(user, user_status:, note: "Test note", acting_as: admin)
    described_class.handle_user_roles(
      admin: acting_as,
      user: user,
      user_params: {
        note_for_current_role: note,
        user_status: user_status
      },
    )
  end

  it "removes negative roles when assigning any elevated role", :aggregate_failures do
    all_negative_roles = %w[limited suspended warned spam comment_suspended]
    all_negative_roles.each { |role| user.add_role(role.to_sym) }
    expect(user.roles.pluck(:name)).to include(*all_negative_roles)

    manage_roles_for(user, user_status: "Admin")
    expect(user.roles.pluck(:name)).not_to include(*all_negative_roles)

    [
      "Super Moderator", "Resource Admin: Tag", "Super Admin", "Trusted",
      "Community Leader Level 1", "Community Leader Level 2", "Good standing", "Tech Admin"
    ].each do |status|
      user.roles.clear
      user.add_role(:suspended)
      expect(user.roles.pluck(:name)).to include("suspended")

      manage_roles_for(user, user_status: status)

      expect(user.roles.pluck(:name)).not_to include("suspended")
    end
  end

  it "removes moderator roles and ignores admin, limited, and warned roles when assigning a negative role",
     :aggregate_failures do
    create(:profile, user: user)
    removed_roles = %w[trusted tag_moderator community_leader_level_1]
    ignored_roles = %w[admin super_moderator tech_admin limited warned]
    ignored_roles.each { |role| user.add_role(role.to_sym) }

    %w[Suspended Spam Limited Warned].each do |status|
      removed_roles.each { |role| user.add_role(role.to_sym) }
      expect(user.roles.pluck(:name)).to include(*removed_roles, *ignored_roles)

      manage_roles_for(user, user_status: status)

      role_names = user.roles.pluck(:name)
      expect(role_names).not_to include(*removed_roles)
      expect(role_names).to include(*ignored_roles)
    end
  end

  it "enqueues spam report resolution when assigning Suspended or Spammer", :aggregate_failures do
    allow(Users::ResolveSpamReportsWorker).to receive(:perform_async)

    manage_roles_for(user, user_status: "Suspended")
    expect(user).to be_suspended
    expect(Users::ResolveSpamReportsWorker).to have_received(:perform_async).with(user.id).once

    manage_roles_for(other_user, user_status: "Spammer")
    expect(other_user).to be_suspended
    expect(Users::ResolveSpamReportsWorker).to have_received(:perform_async).with(other_user.id).once
  end

  it "assigns Warned and removes suspended and spam roles", :aggregate_failures do
    user.add_role(:suspended)
    expect(user.roles.pluck(:name)).to include("suspended")
    expect(user).not_to be_warned
    manage_roles_for(user, user_status: "Warned")
    expect(user).to be_warned
    expect(user.roles.pluck(:name)).not_to include("suspended")

    user.add_role(:spam)
    expect(user.roles.pluck(:name)).to include("spam")
    manage_roles_for(user, user_status: "Warned")
    expect(user).to be_warned
    expect(user.roles.pluck(:name)).not_to include("spam")
  end

  it "updates limited, comment suspended, trusted, base subscriber, and good standing statuses", :aggregate_failures do
    expect(user).not_to be_limited
    manage_roles_for(user, user_status: "Limited")
    expect(user).to be_limited
    manage_roles_for(user, user_status: "Good standing")
    expect(user).not_to be_limited

    manage_roles_for(user, user_status: "Comment Suspended")
    expect(user).to be_comment_suspended
    manage_roles_for(user, user_status: "Trusted")
    expect(user.has_trusted_role?).to be(true)
    expect(user).not_to be_comment_suspended

    expect(user).not_to be_base_subscriber
    manage_roles_for(user, user_status: "Base Subscriber")
    expect(user).to be_base_subscriber
    expect(notify_mailer).to have_received(:base_subscriber_role_email)

    user.roles.clear
    %i[comment_suspended warned trusted community_leader_level_1].each { |role| user.add_role(role) }
    manage_roles_for(user, user_status: "Good standing")
    expect(user.suspended?).to be false
    expect(user.roles.count).to eq(0)
    expect(user.has_trusted_role?).to be false
    expect(user.community_leader?).to be false
  end

  it "updates user to super admin, admin, tech admin, and single resource admin roles", :aggregate_failures do
    expect(user).not_to be_super_admin
    expect(user.has_trusted_role?).to be false
    manage_roles_for(user, user_status: "Super Admin")
    expect(user).to be_super_admin
    expect(user.has_trusted_role?).to be true

    user.roles.clear
    expect(user).not_to be_admin
    expect(user.has_trusted_role?).to be false
    manage_roles_for(user, user_status: "Admin")
    expect(user).to be_admin
    expect(user.has_trusted_role?).to be true

    user.roles.clear
    expect(user).not_to be_tech_admin
    expect(user.single_resource_admin_for?(DataUpdateScript)).to be false
    manage_roles_for(user, user_status: "Tech Admin")
    expect(user).to be_tech_admin
    expect(user.single_resource_admin_for?(DataUpdateScript)).to be true

    user.roles.clear
    expect(user.single_resource_admin_for?(Article)).to be false
    manage_roles_for(user, user_status: "Resource Admin: Article")
    expect(user.single_resource_admin_for?(Article)).to be true
  end

  it "assigns community leader roles, promotes levels, and allows regular admins to assign level 1",
     :aggregate_failures do
    expect(user.community_leader?).to be false
    expect(user.has_trusted_role?).to be false
    manage_roles_for(user, user_status: "Community Leader Level 1")
    expect(user.community_leader_level_1?).to be true
    expect(user.has_trusted_role?).to be true

    manage_roles_for(user, user_status: "Community Leader Level 2")
    expect(user.community_leader_level_2?).to be true
    expect(user.community_leader_level_1?).to be false

    user.roles.clear
    regular_admin = create(:user, :admin, :without_profile, profile_image: nil)
    manage_roles_for(user, user_status: "Community Leader Level 1", acting_as: regular_admin)
    expect(user.community_leader_level_1?).to be true
  end

  describe "Rack::Attack cache invalidation optimization" do
    def stub_cache_delete
      cache_db = ActiveSupport::Cache.lookup_store(:redis_cache_store)
      allow(Rails).to receive(:cache) { cache_db }

      allow(Rails.cache).to receive(:delete)
      allow(Rails.cache).to receive(:delete)
        .with(Rack::Attack::ADMIN_API_CACHE_KEY)
    end

    before do
      admin
      user
      stub_cache_delete
    end

    it "clears Rack::Attack cache if assigned admin role to user" do
      described_class.handle_user_roles(
        admin: admin,
        user: user,
        user_params: { note_for_current_role: "Upgrading to tech admin", user_status: "Super Admin" },
      )

      expect(Rails.cache).to have_received(:delete)
        .with(Rack::Attack::ADMIN_API_CACHE_KEY)
    end

    it "doesn't clear Rack::Attack cache if assigned non-admin role to user" do
      user.add_role(:comment_suspended)
      stub_cache_delete
      described_class.handle_user_roles(
        admin: admin,
        user: user,
        user_params: { note_for_current_role: "Upgrading to trusted user", user_status: "Good standing" },
      )

      expect(Rails.cache).not_to have_received(:delete)
        .with(Rack::Attack::ADMIN_API_CACHE_KEY)
    end

    it "clears Rack::Attack cache when an admin role is revoked" do
      user.add_role(:admin)
      stub_cache_delete

      user.remove_role(:admin)

      expect(Rails.cache).to have_received(:delete)
        .with(Rack::Attack::ADMIN_API_CACHE_KEY)
    end
  end

  describe "when adding the spam role" do
    it "assigns the spam role, schedules spam cleanup workers, and touches user profile", :aggregate_failures do
      profile = instance_double(Profile, touch: true)
      allow(user).to receive(:profile).and_return(profile)

      expect(user).not_to be_spam
      manage_roles_for(user, user_status: "Spam")

      expect(user).to be_spam
      sidekiq_assert_enqueued_with(job: Users::ConfirmFlagReactionsWorker, args: [user.id])
      sidekiq_assert_enqueued_with(job: Users::ResolveSpamReportsWorker, args: [user.id])
      sidekiq_assert_enqueued_with(job: Notifications::RemoveBySpammerWorker, args: [user.id])
      expect(profile).to have_received(:touch)
    end

    it "resolves spam reports, confirms flag reactions, and removes spammer notifications", :aggregate_failures do
      spam_user = other_user
      spam_user.create_profile!
      spam_article = create(:article, user: spam_user, with_tags: false, with_main_image: false)
      report = create(:feedback_message, category: "spam", status: "Open", reported_url: URL.url(spam_article.path))
      flag = create(:reaction, category: "vomit", status: "valid", reactable: spam_article, user: admin)
      spam_follow = create(:follow, follower: spam_user, followable: user)
      spam_comment = create(:comment, user: spam_user, commentable: spam_article)

      create(:notification, notifiable: spam_comment, user: user)
      create(:notification, notifiable: spam_article, action: "Published", user: user)
      create(:notification, notifiable: spam_follow, user: user)

      allow(Users::ResolveSpamReports).to receive(:call).and_call_original
      allow(Users::ConfirmFlagReactions).to receive(:call).and_call_original

      expect(Notification.count).to eq(3)
      expect do
        manage_roles_for(spam_user, user_status: "Spam")
        sidekiq_perform_enqueued_jobs(only: Users::ResolveSpamReportsWorker)
        sidekiq_perform_enqueued_jobs(only: Users::ConfirmFlagReactionsWorker)
        sidekiq_perform_enqueued_jobs(only: Notifications::RemoveBySpammerWorker)
      end.to change(Notification, :count).by(-3)

      expect(spam_user).to be_spam
      expect(Users::ResolveSpamReports).to have_received(:call).with(spam_user)
      expect(report.reload.status).to eq("Resolved")
      expect(Users::ConfirmFlagReactions).to have_received(:call).with(spam_user)
      expect(flag.reload.status).to eq("confirmed")
    end
  end

  context "when not super admin" do
    before do
      admin.remove_role(:super_admin)
      admin.add_role(:admin)
    end

    it "raises exception when trying to upgrade user to restricted roles", :aggregate_failures do
      ["Super Admin", "Admin", "Resource Admin: Article", "Super Moderator", "Community Leader Level 2"].each do |role|
        expect do
          manage_roles_for(user, user_status: role)
        end.to raise_error(StandardError)
      end
    end

    it "raises exception when trying to downgrade a community leader level 2 user to level 1" do
      user.add_role(:community_leader_level_2)

      expect do
        manage_roles_for(user, user_status: "Community Leader Level 1")
      end.to raise_error(StandardError)

      expect(user.reload.community_leader_level_2?).to be(true)
    end
  end

  context "when assigning an unknown resource admin role" do
    it "fails closed before removing negative roles or granting global access", :aggregate_failures do
      user.add_role(:suspended)

      expect do
        manage_roles_for(user, user_status: "Resource Admin: NonExistentResource")
      end.to raise_error(ArgumentError, /Unknown resource admin role/)

      user.reload
      expect(user.suspended?).to be(true)
      expect(user.roles.where(name: SubPermissions::ROLE_NAME)).to be_empty
    end
  end
end
