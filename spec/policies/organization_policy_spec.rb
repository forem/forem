require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe OrganizationPolicy, type: :policy do
  subject(:organization_policy) { described_class.new(user, organization) }

  let_it_be(:org) { create(:organization) }
  let_it_be(:org_admin) do
    create(:user, :without_profile, profile_image: nil).tap do |u|
      create(:organization_membership, user: u, organization: org, type_of_user: "admin")
    end
  end
  let_it_be(:suspended_org_admin) do
    create(:user, :without_profile, :suspended, profile_image: nil).tap do |u|
      create(:organization_membership, user: u, organization: org, type_of_user: "admin")
    end
  end
  let_it_be(:org_member) do
    create(:user, :without_profile, profile_image: nil).tap do |u|
      create(:organization_membership, user: u, organization: org)
    end
  end
  let_it_be(:non_member) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:site_admin) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:super_admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }

  let(:organization) { build_stubbed(:organization) }

  context "when user is not signed-in" do
    let(:user) { nil }

    it { within_block_is_expected.to raise_error(Pundit::NotAuthorizedError) }
  end

  context "when a non-org user" do
    let(:user) { build_stubbed(:user, :without_profile, profile_image: nil) }

    it { is_expected.to forbid_actions(%i[update analytics]) }
    it { is_expected.to permit_action(:create) }
  end

  context "when user is suspended" do
    let(:user) { build(:user, :suspended, :without_profile, profile_image: nil) }

    it { is_expected.to forbid_actions(%i[create update]) }
  end

  context "when user is a suspended or spam org admin" do
    let(:user) { suspended_org_admin }
    let(:organization) { org }

    it { is_expected.to forbid_action(:update) }
  end

  context "when user is an org admin of an org" do
    let(:user) { org_admin }
    let(:organization) { org }

    it { is_expected.to permit_actions(%i[analytics update]) }
  end

  context "when user is a member of an org org" do
    let(:user) { org_member }
    let(:organization) { org }

    it { is_expected.to permit_actions(%i[analytics]) }
  end

  context "when user is a site admin but not an org member" do
    let(:user) { site_admin }

    it { is_expected.to permit_action(:update) }
    it { is_expected.to forbid_action(:admin_delete) }
  end

  context "when user is a super admin but not an org member" do
    let(:user) { super_admin }

    it { is_expected.to permit_actions(%i[update admin_delete analytics]) }
  end

  context "when user is an org admin of another org" do
    let(:user) { org_admin }

    it { is_expected.to forbid_actions(%i[analytics update]) }
  end

  describe "#article_analytics?" do
    let(:organization) { org }

    after { FeatureFlag.remove(:org_article_analytics) }

    it "permits active members when the org feature is enabled" do
      FeatureFlag.enable(:org_article_analytics, FeatureFlag::Actor[org])

      expect(described_class.new(org_member, org)).to permit_action(:article_analytics)
    end

    it "forbids active members when the org feature is disabled" do
      expect(described_class.new(org_member, org)).to forbid_action(:article_analytics)
    end

    it "forbids non-members even when the feature is globally enabled" do
      FeatureFlag.enable(:org_article_analytics)

      expect(described_class.new(non_member, org)).to forbid_action(:article_analytics)
    end
  end
end
