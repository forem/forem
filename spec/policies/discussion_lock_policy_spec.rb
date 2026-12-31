require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe DiscussionLockPolicy do
  subject { described_class.new(locking_user, discussion_lock) }

  let_it_be(:default_locking_user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end

  let(:locking_user) { default_locking_user }
  let(:other_user) { build_stubbed(:user, profile_image: nil) }
  let(:article) { build_stubbed(:article, user: locking_user) }
  let(:discussion_lock) { build_stubbed(:discussion_lock, locking_user: locking_user, article: article) }
  let(:valid_attributes) { %i[article_id notes reason] }

  context "when user is not signed-in" do
    let(:locking_user) { nil }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when user is not the author" do
    let(:discussion_lock) { build_stubbed(:discussion_lock, locking_user: other_user, article: article) }

    it { is_expected.to forbid_actions(%i[create destroy]) }
  end

  context "when user is the author" do
    let(:article) { build_stubbed(:article, user: locking_user) }

    it { is_expected.to permit_actions(%i[create destroy]) }
    it { is_expected.to permit_mass_assignment_of(valid_attributes) }
  end

  context "when user is suspended" do
    before { locking_user.add_role(:suspended) }

    it { is_expected.to forbid_actions(%i[create destroy]) }
  end

  context "when user is an admin" do
    let(:discussion_lock) { build_stubbed(:discussion_lock, locking_user: other_user, article: article) }

    before { locking_user.add_role(:admin) }

    it { is_expected.to permit_actions(%i[create destroy]) }
    it { is_expected.to permit_mass_assignment_of(valid_attributes) }
  end

  context "when user is a super_admin" do
    let(:discussion_lock) { build_stubbed(:discussion_lock, locking_user: other_user, article: article) }

    before { locking_user.add_role(:super_admin) }

    it { is_expected.to permit_actions(%i[create destroy]) }
    it { is_expected.to permit_mass_assignment_of(valid_attributes) }
  end
end
