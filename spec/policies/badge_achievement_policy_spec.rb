require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe BadgeAchievementPolicy do
  subject { described_class.new(user, :badge_achievement) }

  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end

  def grant_sub_permissions(*clauses)
    user.add_role(:single_resource_admin, BadgeAchievement)
    SubPermissions.update_grant(user: user, resource_type: "BadgeAchievement",
                                sub_permissions: SubPermissions.build(allow: clauses))
  end

  context "when user is a regular user" do
    it { is_expected.to forbid_actions(%i[api]) }
  end

  context "when user is an admin" do
    before { user.add_role(:admin) }

    it { is_expected.to permit_actions(%i[api]) }
  end

  context "when user is a super admin" do
    before { user.add_role(:super_admin) }

    it { is_expected.to permit_actions(%i[api]) }
  end

  context "when user is a single resource admin for BadgeAchievement" do
    before { user.add_role(:single_resource_admin, BadgeAchievement) }

    it { is_expected.to permit_actions(%i[api]) }
  end

  context "when user is a single resource admin for Badge" do
    before { user.add_role(:single_resource_admin, Badge) }

    it { is_expected.to forbid_actions(%i[api index show award revoke]) }
  end

  context "when user has restricted BadgeAchievement award-only sub-permission" do
    before { grant_sub_permissions("award") }

    it { is_expected.to permit_actions(%i[award]) }
    it { is_expected.to forbid_actions(%i[api index show revoke]) }
  end

  context "when user has restricted BadgeAchievement revoke-only sub-permission" do
    before { grant_sub_permissions("revoke") }

    it { is_expected.to permit_actions(%i[revoke]) }
    it { is_expected.to forbid_actions(%i[api index show award]) }
  end

  context "when user is suspended with BadgeAchievement sub-permissions" do
    before do
      user.add_role(:suspended)
      grant_sub_permissions("award", "revoke")
    end

    it { is_expected.to forbid_actions(%i[api index show award revoke]) }
  end
end
