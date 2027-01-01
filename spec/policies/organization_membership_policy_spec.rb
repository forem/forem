require "rails_helper"

RSpec.describe OrganizationMembershipPolicy, type: :policy do
  let(:invitee) { build_stubbed(:user, :without_profile, profile_image: nil) }
  let(:other_user) { build_stubbed(:user, :without_profile, profile_image: nil) }
  let(:organization) { build_stubbed(:organization, profile_image: nil) }
  let(:membership) do
    build_stubbed(:organization_membership, user: invitee, organization: organization, type_of_user: "pending")
  end

  context "when user is not signed in" do
    subject { described_class.new(nil, membership) }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when user is the invitee" do
    subject { described_class.new(invitee, membership) }

    it { is_expected.to permit_actions(%i[accept decline]) }
  end

  context "when user is someone else" do
    subject { described_class.new(other_user, membership) }

    it { is_expected.to forbid_actions(%i[accept decline]) }
  end
end
