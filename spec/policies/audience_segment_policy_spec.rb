require "rails_helper"

RSpec.describe AudienceSegmentPolicy, type: :policy do
  subject(:policy) { described_class.new(user, AudienceSegment) }

  let(:user) { create(:user) }

  it "preserves full access for an unrestricted resource grant while scoping visibility to manual segments" do
    user.add_role(:single_resource_admin, AudienceSegment)
    manual = create(:audience_segment, name: "Manual")
    system = AudienceSegment.create!(type_of: :trusted)

    expect(policy).to be_full_access
    expect(policy.visible_segments).to include(manual)
    expect(policy.visible_segments).not_to include(system)
  end

  it "grants global admins full access to both manual and system segments and global sub-permission override" do
    user.add_role(:admin)
    manual = create(:audience_segment, name: "Manual")
    system = AudienceSegment.create!(type_of: :trusted)

    expect(policy).to be_full_access
    expect(policy.visible_segments).to include(manual, system)
    expect(user.sub_permission?(resource: AudienceSegment, clause: "manage_own_drafts")).to be(true)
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
