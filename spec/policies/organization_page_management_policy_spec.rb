require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe OrganizationPageManagementPolicy do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) do
    create(:user, :without_profile, :single_resource_admin, resource: OrganizationPageManagement, profile_image: nil)
  end
  let_it_be(:admin, refind: true) { create(:user, :without_profile, :admin, profile_image: nil) }

  %w[enable_readme update_branding].each do |clause|
    it "allows only fields covered by #{clause}" do
      SubPermissions.update_grant(user: user, resource_type: "OrganizationPageManagement",
                                  sub_permissions: SubPermissions.build(allow: [clause]))
      SubPermissions::PAGE_MANAGEMENT_FIELDS.each do |field, required|
        expect(described_class.new(user, [field]).update?).to eq(required == clause)
        expect(Authorizer.for(user: user).sub_permission?(resource: OrganizationPageManagement, clause: required))
          .to eq(required == clause)
      end
      expect(described_class.new(user, %w[org_readme bg_color_hex]).update?).to be(false)
    end
  end

  it "allows a super admin override but requires a grant for other admins" do
    expect(described_class.new(admin, %w[org_readme]).update?).to be(false)
    admin.add_role(:super_admin)
    expect(described_class.new(admin, %w[org_readme bg_color_hex]).update?).to be(true)
  end

  it "rejects empty requests and unrelated fields even for a super admin" do
    user.add_role(:super_admin)
    [[], %w[members], %w[billing], %w[delete], %w[slug], %w[verified]].each do |fields|
      expect(described_class.new(user, fields).update?).to be(false)
    end
  end
end
