require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ReactionPolicy do
  subject { described_class.new(user, reaction) }

  let_it_be(:regular_user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end

  # The policy reads the reactable type; persistence is covered by request/model specs.
  let(:reactable) { Comment.new }
  let(:reaction) { build_stubbed(:reaction, user: build_stubbed(:user, profile_image: nil), reactable: reactable) }
  let(:user) { regular_user }

  describe ".policy_query_for" do
    subject { described_class.policy_query_for(category: category) }

    ReactionCategory.privileged.each do |category|
      context "when #{category} cateogry" do
        let(:category) { category.to_s }

        it { is_expected.to eq(:privileged_create?) }
      end
    end

    (ReactionCategory.all_slugs - ReactionCategory.privileged).each do |category|
      context "when #{category} category" do
        let(:category) { category.to_s }

        it { is_expected.to eq(:create?) }
      end
    end

    context "when nil category" do
      let(:category) { nil }

      it { is_expected.to eq(:create?) }
    end
  end

  context "when user is not signed in" do
    let(:user) { nil }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when user is signed in" do
    it { is_expected.to permit_actions(%i[index create]) }

    context "when user is suspended" do
      before { user.add_role(:suspended) }

      it { is_expected.to permit_actions(%i[index create]) }
      it { is_expected.to forbid_actions(%i[privileged_create]) }
    end

    context "when user is unadorned with roles" do
      it { is_expected.to permit_actions(%i[index create]) }
      it { is_expected.to forbid_actions(%i[privileged_create]) }
    end

    context "when user is trusted" do
      before { user.add_role(:trusted) }

      it { is_expected.to permit_actions(%i[index create privileged_create]) }
    end

    context "when user is super admin" do
      before { user.add_role(:super_admin) }

      it { is_expected.to permit_actions(%i[index create privileged_create]) }
    end

    context "when user is admin" do
      before { user.add_role(:admin) }

      it { is_expected.to permit_actions(%i[index create privileged_create admin_update admin_invalidate]) }
    end

    context "when user is a support admin and the reaction is on a comment" do
      before { user.add_role(:support_admin) }

      it { is_expected.to permit_actions(%i[admin_invalidate]) }
      it { is_expected.to forbid_actions(%i[admin_update privileged_create]) }
    end

    context "when user is a support admin and the reaction is not on a comment" do
      let(:reactable) { Article.new }

      before { user.add_role(:support_admin) }

      it { is_expected.to forbid_actions(%i[admin_update admin_invalidate]) }
    end

    context "when user is unadorned with roles and the reaction is on a comment" do
      it { is_expected.to forbid_actions(%i[admin_update admin_invalidate]) }
    end
  end
end
