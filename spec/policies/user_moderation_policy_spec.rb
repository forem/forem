require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe UserModerationPolicy do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  describe "#mark_spam?" do
    it "allows super_admin, admin, and super_moderator", :aggregate_failures do
      expect(described_class.new(user, :user_moderation).mark_spam?).to be(false)

      %i[super_admin admin super_moderator].each do |role|
        user.add_role(role)
        expect(described_class.new(user.reload, :user_moderation).mark_spam?).to be(true)
        user.remove_role(role)
        expect(described_class.new(user.reload, :user_moderation).mark_spam?).to be(false)
      end
    end

    it "allows unrestricted UserModeration admins and restricted grants with mark_spam enabled", :aggregate_failures do
      user.add_role(:single_resource_admin, UserModeration)
      expect(described_class.new(user.reload, :user_moderation).mark_spam?).to be(true)
      expect(described_class.new(user.reload, :user_moderation).unrestricted?).to be(true)

      SubPermissions.update_grant(
        user: user,
        resource_type: "UserModeration",
        sub_permissions: SubPermissions.build(allow: ["mark_spam"]),
      )
      expect(described_class.new(user.reload, :user_moderation).mark_spam?).to be(true)
      expect(described_class.new(user.reload, :user_moderation).unrestricted?).to be(false)

      SubPermissions.update_grant(
        user: user,
        resource_type: "UserModeration",
        sub_permissions: SubPermissions.build(allow: []),
      )
      expect(described_class.new(user.reload, :user_moderation).mark_spam?).to be(false)
    end

    it "fails closed for spam or suspended callers even when holding a grant", :aggregate_failures do
      user.add_role(:single_resource_admin, UserModeration)
      SubPermissions.update_grant(
        user: user,
        resource_type: "UserModeration",
        sub_permissions: SubPermissions.build(allow: ["mark_spam"]),
      )

      user.add_role(:suspended)
      expect(described_class.new(user.reload, :user_moderation).mark_spam?).to be(false)

      user.remove_role(:suspended)
      user.add_role(:spam)
      expect(described_class.new(user.reload, :user_moderation).mark_spam?).to be(false)
    end

    it "fails closed on malformed sub_permissions configurations", :aggregate_failures do
      user.add_role(:single_resource_admin, UserModeration)
      role = Role.find_by!(name: SubPermissions::ROLE_NAME, resource_type: "UserModeration", resource_id: nil)

      [{ "version" => 99, "allow" => ["mark_spam"] }, { "allow" => ["mark_spam"] }, "bad"].each do |bad_config|
        UserRole.where(user_id: user.id, role_id: role.id).update_all(sub_permissions: bad_config)
        expect(described_class.new(user.reload, :user_moderation).mark_spam?).to be(false)
      end
    end
  end
end
