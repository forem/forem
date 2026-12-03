require "rails_helper"

RSpec.describe AudienceSegmentPolicy, type: :policy do
  subject(:policy) { described_class.new(user, AudienceSegment) }

  let(:user) { create(:user) }

  it "preserves full access for an unrestricted resource grant" do
    user.add_role(:single_resource_admin, AudienceSegment)
    expect(policy).to be_full_access
  end

  it "preserves full access when a staff member also has a restricted grant" do
    user.add_role(:admin)
    user.add_role(:single_resource_admin, AudienceSegment)
    SubPermissions.update_grant(user: user, resource_type: "AudienceSegment",
                                sub_permissions: SubPermissions.build(allow: []))
    expect(policy).to be_full_access
  end

  it "rejects a stored configuration from an unsupported version" do
    role = user.add_role(:single_resource_admin, AudienceSegment)
    UserRole.where(user: user, role: role).update_all(sub_permissions: { version: 2, allow: ["manage_own_drafts"] })

    expect(policy).not_to be_access
    expect(policy.visible_segments).to be_empty
  end

  it "does not grant segment access to an unrelated resource admin" do
    user.add_role(:single_resource_admin, Billboard)
    expect(policy).not_to be_access
  end
end
