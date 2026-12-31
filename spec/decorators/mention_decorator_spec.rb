require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe MentionDecorator, type: :decorator do
  describe "#formatted_mentionable_type" do
    it "returns the correct mentionable type for mentions on articles" do
      mention = Mention.new(mentionable_type: "Article").decorate
      expect(mention.formatted_mentionable_type).to eq("post")
    end

    it "returns the correct mentionable type for mentions on comments" do
      mention = Mention.new(mentionable_type: "Comment").decorate
      expect(mention.formatted_mentionable_type).to eq("comment")
    end
  end

  describe "#mentioned_by_blocked_user?" do
    let_it_be(:user, refind: true) do
      RequestStore.clear!
      create(:user, :without_profile, profile_image: nil)
    end
    let_it_be(:blocked_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:mention, refind: true) { create(:mention, mentionable: user, user: blocked_user) }

    it "returns true if mentioned user has blocked the mentioner" do
      create(:user_block, blocker: user, blocked: blocked_user, config: "default")

      expect(mention.decorate.mentioned_by_blocked_user?).to be(true)
    end

    it "returns false if mentioned user has not blocked the mentioner" do
      expect(mention.decorate.mentioned_by_blocked_user?).to be(false)
    end
  end
end
