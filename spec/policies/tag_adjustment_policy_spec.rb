require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe TagAdjustmentPolicy, type: :policy do
  subject { described_class.new(user, tag_adjustment) }

  let_it_be(:tag) { create(:tag) }
  let_it_be(:other_tag) { create(:tag) }
  let_it_be(:trusted_user) { create(:user, :without_profile, :trusted, profile_image: nil) }
  let_it_be(:admin_user) { create(:user, :without_profile, :admin, profile_image: nil) }
  let_it_be(:super_moderator_user) { create(:user, :without_profile, :super_moderator, profile_image: nil) }
  let_it_be(:suspended_admin) { create(:user, :without_profile, :admin, :suspended, profile_image: nil) }
  let_it_be(:trusted_tag_moderator) do
    create(:user, :without_profile, :trusted, profile_image: nil).tap { |u| u.add_role(:tag_moderator, tag) }
  end
  let_it_be(:untrusted_tag_moderator) do
    create(:user, :without_profile, profile_image: nil).tap { |u| u.add_role(:tag_moderator, tag) }
  end
  let_it_be(:community_leader) do
    create(:user, :without_profile, :trusted, :community_leader_level_1, profile_image: nil)
  end

  let(:creator) { build_stubbed(:user, :without_profile, profile_image: nil) }
  let(:tag_adjustment) { build_stubbed(:tag_adjustment, user: creator, tag: tag) }

  context "when user is not signed-in" do
    let(:user) { nil }

    it { within_block_is_expected.to raise_error(ApplicationPolicy::UserRequiredError) }
  end

  context "when user is a regular trusted member" do
    let(:user) { trusted_user }

    it { is_expected.to forbid_action(:destroy) }
  end

  context "when user is an admin in good standing" do
    let(:user) { admin_user }

    it { is_expected.to permit_action(:destroy) }
  end

  context "when user is a super moderator in good standing" do
    let(:user) { super_moderator_user }

    it { is_expected.to permit_action(:destroy) }
  end

  context "when user is suspended" do
    let(:user) { suspended_admin }

    it "raises ApplicationPolicy::UserSuspendedError on destroy?" do
      expect { described_class.new(user, tag_adjustment).destroy? }
        .to raise_error(ApplicationPolicy::UserSuspendedError)
    end
  end

  context "when user is a trusted tag moderator for the adjustment's tag" do
    let(:creator) { trusted_tag_moderator }
    let(:user) { creator }

    it { is_expected.to permit_action(:destroy) }

    context "when the adjustment belongs to another user" do
      let(:other_user) { build_stubbed(:user, :without_profile, profile_image: nil) }
      let(:tag_adjustment) { build_stubbed(:tag_adjustment, user: other_user, tag: tag) }

      it { is_expected.to forbid_action(:destroy) }
    end

    context "when the adjustment is for a different tag" do
      let(:tag_adjustment) { build_stubbed(:tag_adjustment, user: creator, tag: other_tag) }

      it { is_expected.to forbid_action(:destroy) }
    end
  end

  context "when user holds the tag moderator role but is not trusted" do
    let(:creator) { untrusted_tag_moderator }
    let(:user) { creator }

    it { is_expected.to forbid_action(:destroy) }
  end

  context "when user is a community leader without a tag moderator role for the tag" do
    let(:creator) { community_leader }
    let(:user) { creator }

    it { is_expected.to forbid_action(:destroy) }
  end

  context "when user created the adjustment but is no longer a tag moderator for that tag" do
    let(:creator) { trusted_user }
    let(:user) { creator }

    it { is_expected.to forbid_action(:destroy) }
  end

  context "when the adjustment has no associated tag" do
    let(:tag_adjustment) { build_stubbed(:tag_adjustment, user: creator, tag: nil) }

    context "when user is the creator with a tag moderator role on another tag" do
      let(:creator) { trusted_tag_moderator }
      let(:user) { creator }

      it { is_expected.to forbid_action(:destroy) }
    end

    context "when user is an admin in good standing" do
      let(:user) { admin_user }

      it { is_expected.to permit_action(:destroy) }
    end
  end
end
