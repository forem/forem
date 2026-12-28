require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"
require "requests/shared_examples/internal_policy_dependant_request"

RSpec.describe "/admin/content_manager/badge_achievements" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:regular_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:badge, refind: true) { create(:badge, title: "Not 'Hello, world!'") }
  let(:params) do
    {
      badge: {
        title: "Hello, world!",
        slug: "greeting-badge",
        description: "Awarded to welcoming users",
        badge_image: Rack::Test::UploadedFile.new("spec/support/fixtures/images/image1.jpeg", "image/jpeg")
      }
    }
  end

  it_behaves_like "an InternalPolicy dependant request", Badge do
    let(:user) { regular_user }
    let(:request) { get admin_badges_path }
  end

  describe "GET /admin/content_manager/badge_achievements" do
    let_it_be(:second_badge) { create(:badge, title: "Second Badge") }
    let_it_be(:older_achievement) { create(:badge_achievement, user: regular_user, badge: badge) }
    let_it_be(:newer_achievement) { create(:badge_achievement, user: other_user, badge: second_badge) }

    let(:user) { regular_user }

    before do
      sign_in admin
    end

    it "orders badge achievements by id descending, trims heavy columns, and avoids exact count queries" do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        queries << payload[:sql]
      end

      begin
        get admin_badge_achievements_path
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      expect(response).to have_http_status(:ok)
      newer_pos = response.body.index(newer_achievement.user.username)
      older_pos = response.body.index(older_achievement.user.username)
      expect(newer_pos).to be < older_pos

      badge_achievement_queries = queries.grep(/FROM "badge_achievements"/i)
      expect(badge_achievement_queries.size).to eq(1)
      expect(badge_achievement_queries.first).to include('ORDER BY "badge_achievements"."id" DESC')
      expect(badge_achievement_queries.first).not_to include("rewarding_context_message")
      expect(badge_achievement_queries).to all(exclude("COUNT("))
    end

    it "filters badge achievements by user_id_eq" do
      get admin_badge_achievements_path, params: { q: { user_id_eq: user.id } }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(user.username)
      expect(response.body).not_to include(other_user.username)
    end
  end

  describe "POST /admin/content_manager/badge_achievements/award_badges" do
    let(:user) { regular_user }
    let(:user2) { other_user }
    let(:usernames_string) { "#{user.username}, #{user2.username}" }
    let(:usernames_array) { [user.username, user2.username] }
    let(:expected_message) do
      "Congrats on your achievement! 🎉 And thank you for being " \
        "such a vital part of #{Settings::Community.community_name}!"
    end

    before do
      sign_in admin
      allow(BadgeAchievements::BadgeAwardWorker).to receive(:perform_async)
    end

    context "when the user is a single resource admin" do
      it "awards the badge" do
        user.add_role(:single_resource_admin, BadgeAchievement)
        sign_in user
        allow(BadgeAchievements::BadgeAwardWorker).to receive(:perform_async)

        post admin_badge_achievements_award_badges_path, params: {
          badge: badge.slug,
          usernames: usernames_string,
          message_markdown: "you got a badge nice one"
        }
        expect(BadgeAchievements::BadgeAwardWorker).to have_received(:perform_async).with(
          usernames_array, badge.slug, "you got a badge nice one", false
        )
        expect(request.flash[:success]).to include("Badges are being rewarded. The task will finish shortly.")
      end
    end

    it "awards badges" do
      allow(BadgeAchievements::BadgeAwardWorker).to receive(:perform_async)
      post admin_badge_achievements_award_badges_path, params: {
        badge: badge.slug,
        usernames: usernames_string,
        message_markdown: "Hinder me? Thou fool. No living man may hinder me!"
      }
      expect(BadgeAchievements::BadgeAwardWorker).to have_received(:perform_async).with(
        usernames_array,
        badge.slug,
        "Hinder me? Thou fool. No living man may hinder me!",
        false,
      )
      expect(request.flash[:success]).to include("Badges are being rewarded. The task will finish shortly.")
    end

    it "awards badges with default a message" do
      allow(BadgeAchievements::BadgeAwardWorker).to receive(:perform_async)
      post admin_badge_achievements_award_badges_path, params: {
        badge: badge.slug,
        usernames: usernames_string,
        message_markdown: ""
      }
      expect(BadgeAchievements::BadgeAwardWorker)
        .to have_received(:perform_async).with(usernames_array,
                                               badge.slug,
                                               expected_message,
                                               false)
      expect(request.flash[:success]).to include("Badges are being rewarded. The task will finish shortly.")
    end

    it "includes default description if passed as true" do
      allow(BadgeAchievements::BadgeAwardWorker).to receive(:perform_async)
      post admin_badge_achievements_award_badges_path, params: {
        badge: badge.slug,
        usernames: usernames_string,
        message_markdown: "",
        include_default_description: "1"
      }
      expect(BadgeAchievements::BadgeAwardWorker)
        .to have_received(:perform_async).with(usernames_array,
                                               badge.slug,
                                               expected_message,
                                               true)
      expect(request.flash[:success]).to include("Badges are being rewarded. The task will finish shortly.")
    end

    it "does not include default description if passed as false" do
      allow(BadgeAchievements::BadgeAwardWorker).to receive(:perform_async)
      post admin_badge_achievements_award_badges_path, params: {
        badge: badge.slug,
        usernames: usernames_string,
        message_markdown: "",
        include_default_description: "0"
      }
      expect(BadgeAchievements::BadgeAwardWorker)
        .to have_received(:perform_async).with(usernames_array,
                                               badge.slug,
                                               expected_message,
                                               false)
      expect(request.flash[:success]).to include("Badges are being rewarded. The task will finish shortly.")
    end

    it "does not award a badge and raises an error if a badge is not specified" do
      post admin_badge_achievements_award_badges_path, params: {
        usernames: usernames_string,
        message_markdown: ""
      }
      expect(BadgeAchievements::BadgeAwardWorker)
        .not_to have_received(:perform_async).with(usernames_array,
                                                   badge.slug,
                                                   "",
                                                   false)
    end

    it "does not award a badge if the username provided is not lowercase" do
      post admin_badge_achievements_award_badges_path, params: {
        badge: badge.slug,
        usernames: user.username.upcase,
        message_markdown: ""
      }
      expect(BadgeAchievements::BadgeAwardWorker)
        .not_to have_received(:perform_async).with(user.username.upcase,
                                                   badge.slug,
                                                   "",
                                                   false)
    end
  end

  describe "DELETE /admin/content_manager/badge_achievements/:id" do
    let!(:badge_achievement) { create(:badge_achievement, user: regular_user, badge: badge) }

    before do
      sign_in admin
    end

    it "deletes the badge_achievement" do
      expect do
        delete admin_badge_achievement_path(badge_achievement.id)
      end.to change(BadgeAchievement, :count).by(-1)
    end
  end

  describe "restricted BadgeAchievement sub-permission UI parity" do
    let_it_be(:existing_achievement, refind: true) do
      create(:badge_achievement, user: regular_user, badge: badge)
    end

    let(:target_user) { regular_user }

    def grant_restricted(*clauses)
      create(:user, :without_profile, profile_image: nil).tap do |u|
        u.add_role(:single_resource_admin, BadgeAchievement)
        SubPermissions.update_grant(
          user: u,
          resource_type: "BadgeAchievement",
          sub_permissions: SubPermissions.build(allow: clauses),
        )
      end
    end

    it "allows award-only grants to award badges while blocking index and destroy", :aggregate_failures do
      award_bot = grant_restricted("award")
      allow(BadgeAchievements::BadgeAwardWorker).to receive(:perform_async)
      sign_in award_bot

      expect { get admin_badge_achievements_path }.to raise_error(Pundit::NotAuthorizedError)
      expect { delete admin_badge_achievement_path(existing_achievement.id) }.to raise_error(Pundit::NotAuthorizedError)

      Audit::Subscribe.listen(:moderator)
      begin
        post admin_badge_achievements_award_badges_path, params: {
          badge: badge.slug,
          usernames: target_user.username,
          message_markdown: "challenge winner"
        }
        expect(response).to redirect_to(admin_badge_achievements_award_badges_path)
        expect(BadgeAchievements::BadgeAwardWorker).to have_received(:perform_async).once
        audit = AuditLog.find_by(user_id: award_bot.id, slug: "admin_badge_achievement_award_queued")
        expect(audit).to be_present
        expect(audit.data).to include("badge_slug" => badge.slug, "recipient_count" => 1)
        expect(audit.data.keys).not_to include("message_markdown")
      ensure
        Audit::Subscribe.forget(:moderator)
      end
    end

    it "allows revoke-only grants to destroy achievements while blocking index and award", :aggregate_failures do
      revoke_bot = grant_restricted("revoke")
      sign_in revoke_bot

      expect { get admin_badge_achievements_path }.to raise_error(Pundit::NotAuthorizedError)
      expect { get admin_badge_achievements_award_badges_path }.to raise_error(Pundit::NotAuthorizedError)
      expect do
        post admin_badge_achievements_award_badges_path, params: {
          badge: badge.slug,
          usernames: target_user.username
        }
      end.to raise_error(Pundit::NotAuthorizedError)

      Audit::Subscribe.listen(:moderator)
      begin
        expect do
          delete admin_badge_achievement_path(existing_achievement.id)
        end.to change(BadgeAchievement, :count).by(-1)
        expect(response).to have_http_status(:ok)
        expect(AuditLog.where(user_id: revoke_bot.id, slug: "admin_badge_achievement_destroy").count).to eq(1)
      ensure
        Audit::Subscribe.forget(:moderator)
      end
    end
  end
end
