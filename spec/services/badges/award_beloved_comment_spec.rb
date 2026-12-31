require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Badges::AwardBelovedComment, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:commenter, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, user: commenter, commentable: article) }
  let_it_be(:badge) { create(:badge, title: "Beloved comment", slug: "beloved-comment") }

  describe ".call" do
    it "awards beloved comment to folks who have a qualifying comment" do
      comment.update(public_reactions_count: 25)
      expect do
        described_class.call
      end.to change(BadgeAchievement, :count).by(1)
    end

    it "does not reward beloved comment to non-qualifying comment" do
      expect do
        described_class.call
      end.not_to change(BadgeAchievement, :count)
    end

    it "awards a user only once even when they have multiple qualifying comments" do
      article = comment.commentable
      comment.update!(public_reactions_count: 25)
      create(:comment, user: comment.user, commentable: article, public_reactions_count: 30)

      expect do
        described_class.call
      end.to change(BadgeAchievement, :count).by(1)
    end

    it "skips users who already hold the beloved-comment badge" do
      comment.update!(public_reactions_count: 25)
      described_class.call

      expect do
        described_class.call
      end.not_to change(BadgeAchievement, :count)
    end

    it "skips orphaned comments without a user" do
      comment.update_columns(public_reactions_count: 25, user_id: nil)

      expect do
        described_class.call
      end.not_to change(BadgeAchievement, :count)
    end
  end
end
