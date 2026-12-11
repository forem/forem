require "rails_helper"

RSpec.describe OrganizationDirectoryPolicy do
  let(:user) { create(:user) }

  %i[admin tech_admin].each do |role|
    it "requires a directory grant even for #{role}" do
      user.add_role(role)
      expect(described_class.new(user, %w[directory_intro]).update?).to be(false)
    end
  end

  it "checks each field against its own clause" do
    user.add_role(:single_resource_admin, OrganizationDirectory)
    SubPermissions.update_grant(user: user, resource_type: "OrganizationDirectory",
                                sub_permissions: SubPermissions.build(allow: %w[update_intro update_featured]))
    expect(described_class.new(user, %w[directory_intro directory_featured]).update?).to be(true)
    expect(described_class.new(user, %w[directory_intro directory_priority]).update?).to be(false)
    expect(described_class.new(user, %w[directory_categories]).update?).to be(false)
  end
end
