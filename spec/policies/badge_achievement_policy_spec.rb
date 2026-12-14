require "rails_helper"

RSpec.describe BadgeAchievementPolicy do
  subject { described_class.new(user, :badge_achievement) }

  context "when user is a regular user" do
    let(:user) { create(:user) }

    it { is_expected.to forbid_actions(%i[api]) }
  end

  context "when user is an admin" do
    let(:user) { create(:user, :admin) }

    it { is_expected.to permit_actions(%i[api]) }
  end

  context "when user is a super admin" do
    let(:user) { create(:user, :super_admin) }

    it { is_expected.to permit_actions(%i[api]) }
  end

  context "when user is a single resource admin for BadgeAchievement" do
    let(:user) { create(:user).tap { |u| u.add_role(:single_resource_admin, BadgeAchievement) } }

    it { is_expected.to permit_actions(%i[api]) }
  end

  context "when user is a single resource admin for Badge" do
    let(:user) { create(:user).tap { |u| u.add_role(:single_resource_admin, Badge) } }

    it { is_expected.to forbid_actions(%i[api index show award revoke]) }
  end

  context "when user has restricted BadgeAchievement award-only sub-permission" do
    let(:user) do
      create(:user).tap do |u|
        u.add_role(:single_resource_admin, BadgeAchievement)
        SubPermissions.update_grant(
          user: u,
          resource_type: "BadgeAchievement",
          sub_permissions: SubPermissions.build(allow: %w[award]),
        )
      end
    end

    it { is_expected.to permit_actions(%i[award]) }
    it { is_expected.to forbid_actions(%i[api index show revoke]) }
  end

  context "when user has restricted BadgeAchievement revoke-only sub-permission" do
    let(:user) do
      create(:user).tap do |u|
        u.add_role(:single_resource_admin, BadgeAchievement)
        SubPermissions.update_grant(
          user: u,
          resource_type: "BadgeAchievement",
          sub_permissions: SubPermissions.build(allow: %w[revoke]),
        )
      end
    end

    it { is_expected.to permit_actions(%i[revoke]) }
    it { is_expected.to forbid_actions(%i[api index show award]) }
  end

  context "when user is suspended with BadgeAchievement sub-permissions" do
    let(:user) do
      create(:user, :suspended).tap do |u|
        u.add_role(:single_resource_admin, BadgeAchievement)
        SubPermissions.update_grant(
          user: u,
          resource_type: "BadgeAchievement",
          sub_permissions: SubPermissions.build(allow: %w[award revoke]),
        )
      end
    end

    it { is_expected.to forbid_actions(%i[api index show award revoke]) }
  end
end
