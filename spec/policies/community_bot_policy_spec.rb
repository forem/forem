require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe CommunityBotPolicy, type: :policy do
  subject { described_class.new(user, record) }

  before_all { RequestStore.clear! }

  let_it_be(:subforem) { create(:subforem) }
  let_it_be(:bot_user) do
    create(:user, :without_profile, profile_image: nil, type_of: :community_bot, onboarding_subforem_id: subforem.id)
  end
  let_it_be(:admin_user) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:super_moderator) { create(:user, :super_moderator, :without_profile, profile_image: nil) }
  let_it_be(:moderator_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:regular_user) { create(:user, :without_profile, profile_image: nil) }

  before do
    allow(moderator_user).to receive(:subforem_moderator?).with(subforem: subforem).and_return(true)
  end

  context "when record is a User (bot)" do
    let(:record) { bot_user }

    context "when user is a super admin" do
      let(:user) { admin_user }

      it { is_expected.to permit_actions %i[index new create show edit update toggle_enabled destroy] }
    end

    context "when user is a super moderator" do
      let(:user) { super_moderator }

      it { is_expected.to permit_actions %i[index new create show edit update toggle_enabled destroy] }
    end

    context "when user is a subforem moderator" do
      let(:user) { moderator_user }

      it { is_expected.to permit_actions %i[index new create show edit update toggle_enabled destroy] }
    end

    context "when user is a regular user" do
      let(:user) { regular_user }

      it { is_expected.to forbid_actions %i[index new create show edit update toggle_enabled destroy] }
    end

    context "when user is not signed in" do
      let(:user) { nil }

      it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
    end
  end

  context "when record is a Subforem" do
    let(:record) { subforem }

    context "when user is a super admin" do
      let(:user) { admin_user }

      it { is_expected.to permit_actions %i[index new create show edit update toggle_enabled destroy] }
    end

    context "when user is a super moderator" do
      let(:user) { super_moderator }

      it { is_expected.to permit_actions %i[index new create show edit update toggle_enabled destroy] }
    end

    context "when user is a subforem moderator" do
      let(:user) { moderator_user }

      it { is_expected.to permit_actions %i[index new create show edit update toggle_enabled destroy] }
    end

    context "when user is a regular user" do
      let(:user) { regular_user }

      it { is_expected.to forbid_actions %i[index new create show edit update toggle_enabled destroy] }
    end
  end

  context "when record is a regular user (not a bot)" do
    let(:record) { regular_user }

    context "when user is a super admin" do
      let(:user) { admin_user }

      it { is_expected.to permit_actions %i[index new create show edit update toggle_enabled destroy] }
    end

    context "when user is a regular user" do
      let(:user) { regular_user }

      it { is_expected.to forbid_actions %i[index new create show edit update toggle_enabled destroy] }
    end
  end
end
