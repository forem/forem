require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Follow do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:tag, refind: true) { create(:tag) }
  let_it_be(:user_2, refind: true) { create(:user, :without_profile, profile_image: nil) }

  describe "validations" do
    subject { user.follow(user_2) }

    it { is_expected.to validate_inclusion_of(:subscription_status).in_array(%w[all_articles none]) }
    it { is_expected.to validate_presence_of(:followable_type) }
    it { is_expected.to validate_presence_of(:follower_type) }
    it { is_expected.to validate_presence_of(:subscription_status) }
  end

  it "follows user" do
    user.follow(user_2)
    expect(user.following?(user_2)).to be(true)
  end

  it "calculates points with explicit and implicit combined" do
    user.follow(tag)
    follow = described_class.last
    follow.explicit_points = 2.0
    follow.implicit_points = 3.0
    follow.save
    expect(follow.points).to eq(5.0)
  end

  context "when enqueuing jobs" do
    it "enqueues send notification worker" do
      user.update_column(:badge_achievements_count, 3)
      expect do
        described_class.create(follower: user, followable: user_2)
      end.to change(Follows::SendEmailNotificationWorker.jobs, :size).by(1)
    end

    it "does not enqueue send notification worker if user has no badge achievements" do
      expect do
        described_class.create(follower: user, followable: user_2)
      end.not_to change(Follows::SendEmailNotificationWorker.jobs, :size)
    end
  end

  context "when updating user activities" do
    def users_selects(&block)
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].start_with?('SELECT "users".*') }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
      queries
    end

    it "reuses the follower loaded by touch_follower instead of reloading it" do
      follower = User.find(user.id)
      followed = User.find(user_2.id)

      queries = users_selects { follower.follow(followed) }

      expect(queries.size).to eq(1)
      activity = UserActivity.find_by(user_id: follower.id)
      expect(activity.alltime_users).to eq([followed.id])
      expect(activity.last_activity_at).to be_present
    end

    it "updates an existing activity row with the follower's current follows" do
      UserActivity.create!(user: user)
      described_class.create!(follower: user, followable: tag)
      described_class.create!(follower: User.find(user.id), followable: user_2)

      activity = UserActivity.find_by(user_id: user.id)
      expect(activity.alltime_users).to eq([user_2.id])
      expect(activity.alltime_tags).to eq([tag.name])
    end

    it "still refreshes activities when a follow is destroyed" do
      follow = described_class.create!(follower: user, followable: user_2)
      described_class.find(follow.id).destroy

      expect(UserActivity.find_by(user_id: user.id).alltime_users).to eq([])
    end
  end

  context "when creating and inline" do
    it "touches the follower user while creating" do
      timestamp = 1.day.ago
      user.update_columns(updated_at: timestamp, last_followed_at: timestamp)
      described_class.create!(follower: user, followable: user_2)

      user.reload
      expect(user.updated_at).to be > timestamp
      expect(user.last_followed_at).to be > timestamp
    end

    it "sends an email notification" do
      allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
      user.update_column(:badge_achievements_count, 1)
      user_2.notification_setting.update(email_follower_notifications: true)
      expect do
        Sidekiq::Testing.inline! do
          described_class.create!(follower: user, followable: user_2)
        end
      end.to change(EmailMessage, :count).by(1)
    end
  end

  describe "scopes" do
    describe ".non_suspended" do
      let_it_be(:suspended_user) { create(:user, :suspended, :without_profile, profile_image: nil) }
      let_it_be(:spam_user) { create(:user, :spam, :without_profile, profile_image: nil) }

      before_all do
        user.follow(user_2)
        user.follow(tag)
        suspended_user.follow(user_2)
        spam_user.follow(user_2)
      end

      it "excludes suspended users from the result", :aggregate_failures do
        result = described_class.non_suspended(user_2.class.name, user_2.id)
        expect(result.map(&:follower)).to include(user)
        expect(result.map(&:follower)).not_to include(suspended_user)
        expect(result.map(&:follower)).not_to include(spam_user)
      end

      it "filters by followable type and id", :aggregate_failures do
        result = described_class.non_suspended("ActsAsTaggableOn::Tag", tag.id)
        expect(result.map(&:follower)).to include(user)
        expect(result.map(&:follower)).not_to include(user_2)
        expect(result.map(&:follower)).not_to include(suspended_user)
      end

      it "includes only Users in the result" do
        result = described_class.non_suspended(user_2.class.name, user_2.id)
        expect(result.map(&:follower).all?(User)).to be(true)
      end

      it "excludes a follower with both a good role and a suspended role", :aggregate_failures do
        trusted_follower = create(:user, :trusted, :tag_moderator, :without_profile, profile_image: nil)
        trusted_follower.follow(user_2)
        trusted_then_suspended = create(:user, :trusted, :suspended, :without_profile, profile_image: nil)
        trusted_then_suspended.follow(user_2)

        result = described_class.non_suspended(user_2.class.name, user_2.id)
        expect(result.map(&:follower)).to include(trusted_follower)
        expect(result.map(&:follower)).not_to include(trusted_then_suspended)
      end

      it "uses a NOT EXISTS anti-join against users_roles with role_id expression guard", :aggregate_failures do
        sql = described_class.non_suspended(user_2.class.name, user_2.id).to_sql
        expect(sql).to include("NOT EXISTS")
        expect(sql).to include("INNER JOIN roles ON roles.id = (users_roles.role_id + 0)")
        expect(sql).not_to include("LEFT JOIN")
        expect(sql).not_to include("DISTINCT")
      end

      # Additional test cases for more edge cases
    end
  end

  describe "database indexes" do
    it "has a partial index on follower_id for tag follow lookups" do
      index = described_class.connection.indexes(:follows).detect do |i|
        i.name == "index_follows_on_follower_id_for_tags"
      end
      expect(index).to be_present
      expect(index.columns).to eq(%w[follower_id])
      expect(index.where).to include("'ActsAsTaggableOn::Tag'")
    end
  end
end
