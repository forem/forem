require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe ApiSecretPolicy, type: :policy do
  subject { described_class.new(user, api_secret) }

  before_all { RequestStore.clear! }

  let_it_be(:persisted_user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  let(:valid_attributes) { %i[description] }
  let(:owner) { build_stubbed(:user, :without_profile, profile_image: nil) }
  let(:api_secret) { build_stubbed(:api_secret, user: owner) }

  context "when user is not signed in" do
    let(:user) { nil }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when user owns the secret" do
    let(:user) { owner }

    it { is_expected.to permit_actions %i[create destroy] }
    it { is_expected.to permit_mass_assignment_of(valid_attributes) }
  end

  context "when user does not own the secret" do
    let(:user) { build_stubbed(:user, :without_profile, profile_image: nil) }

    it { is_expected.to permit_actions %i[create] }
    it { is_expected.to forbid_actions %i[destroy] }
    it { is_expected.to permit_mass_assignment_of(valid_attributes) }
  end

  context "when the user is suspended" do
    let(:user) { persisted_user.tap { |u| u.add_role(:suspended) } }

    it { is_expected.to forbid_actions %i[create] }
  end

  context "when the user has a spam role" do
    let(:user) { persisted_user.tap { |u| u.add_role(:spam) } }

    it { is_expected.to forbid_actions %i[create] }
  end
end
