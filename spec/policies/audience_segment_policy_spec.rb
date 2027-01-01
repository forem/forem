require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AudienceSegmentPolicy, type: :policy do
  subject(:policy) { described_class.new(user, AudienceSegment) }

  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:manual) { create(:audience_segment, name: "Manual") }
  let_it_be(:system) { AudienceSegment.create!(type_of: :trusted) }

  it "preserves full access for an unrestricted resource grant while scoping visibility to manual segments" do
    user.add_role(:single_resource_admin, AudienceSegment)

    expect(policy).to be_full_access
    expect(policy.visible_segments).to include(manual)
    expect(policy.visible_segments).not_to include(system)
  end

  it "grants global admins full access to both manual and system segments and global sub-permission override" do
    user.add_role(:admin)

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
