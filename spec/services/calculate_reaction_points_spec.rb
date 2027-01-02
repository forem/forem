require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe CalculateReactionPoints, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil, registered_at: 20.days.ago) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:second_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:second_article) { create(:article, user: second_user, with_tags: false, with_main_image: false) }
  let(:reaction) { build(:reaction, reactable: article, user: user) }
  let(:calculated_points) { described_class.call(reaction) }

  it "assigns 0 points if reaction is invalid" do
    reaction.status = "invalid"
    expect(calculated_points).to eq(0)
  end

  context "when reaction is to comment on author's post" do
    let(:comment) { build(:comment, commentable: article, user: second_user) }
    let(:reaction) { build(:reaction, reactable: comment, user: user) }

    it "assigns extra 5 points" do
      expect(calculated_points).to eq(5.0)
    end

    it "does not extra 5 points if comment from other author" do
      comment = create(:comment, commentable: second_article, user: second_user)
      comment_reaction = create(:reaction, reactable: comment, user: user)
      expect(comment_reaction.points).to eq(1)
    end
  end

  it "assigns the correct points if reaction is confirmed" do
    reaction_points = reaction.points
    reaction.status = "confirmed"
    expect(calculated_points).to eq(reaction_points * 2)
  end

  context "when newish user" do
    let_it_be(:newish_user, refind: true) do
      create(:user, :without_profile, profile_image: nil, registered_at: 3.days.ago)
    end
    let(:reaction) { build(:reaction, reactable: article, user: newish_user) }

    it "assigns fractional points to new users on create" do
      expect(calculated_points).to be_within(0.1).of(0.3)
    end

    it "assigns full points to new user who is also trusted" do
      allow(newish_user).to receive(:trusted?).and_return(true)
      expect(calculated_points).to be_within(0.1).of(1.0)
    end

    it "assigns full points to new users who is admin" do
      newish_user.add_role(:admin)
      expect(calculated_points).to be_within(0.1).of(1.0)
    end
  end

  it "Does not assign new fractional logic on re-save" do
    reaction.save
    original_points = reaction.points
    reaction.user.update_column(:registered_at, 7.days.ago)

    expect(calculated_points).to eq(original_points)
  end
end
