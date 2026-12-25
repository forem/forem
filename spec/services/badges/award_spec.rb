require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Badges::Award, type: :service do
  describe ".call" do
    let_it_be(:badge) do
      RequestStore.clear!
      create(:badge, title: "one-year-club")
    end
    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }

    it "awards badges" do
      expect do
        described_class.call(User.all, "one-year-club", "Congrats on a badge!", include_default_description: true)
      end.to change(BadgeAchievement, :count).by(2)
    end

    it "creates correct badge achievements" do
      described_class.call(User.all, "one-year-club", "Congrats on a badge!", include_default_description: true)
      expect(user.badge_achievements.pluck(:badge_id)).to eq([badge.id])
      expect(user2.badge_achievements.pluck(:rewarding_context_message_markdown))
        .to eq(["Congrats on a badge!"])
    end

    it "creates correct badge achievements without default description" do
      described_class.call(User.all, "one-year-club", "Congrats on a badge!", include_default_description: false)
      expect(user.badge_achievements.pluck(:include_default_description)).to eq([false])
    end

    it "creates correct badge achievements with default description" do
      described_class.call(User.all, "one-year-club", "Congrats on a badge!", include_default_description: true)
      expect(user.badge_achievements.pluck(:include_default_description)).to eq([true])
    end

    it "doesn't award badges to spam accounts" do
      spammer = create(:user, username: "spam_account")

      described_class.call(User.all, "one-year-club", "Congrats on a badge!", include_default_description: true)
      expect(user.badge_achievements.any?).to be true
      expect(spammer.badge_achievements.any?).to be false
    end

    it "skips users who already hold a single-award badge" do
      create(:badge_achievement, user: user, badge: badge)

      expect do
        described_class.call(
          User.where(id: [user.id, user2.id]),
          "one-year-club",
          "Congrats!",
          include_default_description: true,
        )
      end.to change(BadgeAchievement, :count).by(1)

      expect(user.badge_achievements.count).to eq(1)
      expect(user2.badge_achievements.count).to eq(1)
    end
  end
end
