require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Badges::AwardFirstPost do
  before_all { RequestStore.clear! }

  let_it_be(:badge) { create(:badge, title: "Writing Debut") }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, :past, past_published_at: 2.days.ago, user: user, with_tags: false, with_main_image: false)
  end

  describe ".call" do
    context "when the article is created outside the award window" do
      it "does not award the badge for an article created more than a week ago" do
        article.update_columns(published_at: 2.weeks.ago)
        expect { described_class.call }.not_to change(BadgeAchievement, :count)
      end

      it "does not award the badge for an article created less than an hour ago" do
        article.update_columns(published_at: Time.current)
        expect { described_class.call }.not_to change(BadgeAchievement, :count)
      end
    end

    context "when the article is created within the award window" do
      it "awards the badge" do
        expect { described_class.call }.to change(BadgeAchievement, :count).by(1)
      end

      it "does not award the badge if the article score is less than zero" do
        article.update_columns(score: -1)
        expect { described_class.call }.not_to change(BadgeAchievement, :count)
      end
    end

    context "when the user has a spam or suspended role" do
      it "does not award the badge to a spam user" do
        user.add_role(:spam)
        expect { described_class.call }.not_to change(BadgeAchievement, :count)
      end

      it "does not award the badge to a suspended user" do
        user.add_role(:suspended)
        expect { described_class.call }.not_to change(BadgeAchievement, :count)
      end
    end
  end
end
