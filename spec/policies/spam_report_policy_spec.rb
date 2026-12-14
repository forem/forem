require "rails_helper"

RSpec.describe SpamReportPolicy do
  let(:user) { create(:user) }

  describe "#create?" do
    it "allows super_admin without an explicit grant, but denies regular admin without a grant",
       :aggregate_failures do
      expect(described_class.new(create(:user, :super_admin), SpamReport).create?).to be(true)
      expect(described_class.new(create(:user, :admin), SpamReport).create?).to be(false)
      expect(described_class.new(user, SpamReport).create?).to be(false)
    end

    it "allows unrestricted SpamReport resource admins and restricted grants with submit enabled",
       :aggregate_failures do
      user.add_role(:single_resource_admin, SpamReport)
      expect(described_class.new(user.reload, SpamReport).create?).to be(true)

      SubPermissions.update_grant(user: user, resource_type: "SpamReport",
                                  sub_permissions: SubPermissions.build(allow: %w[submit]))
      expect(described_class.new(user.reload, SpamReport).create?).to be(true)

      SubPermissions.update_grant(user: user, resource_type: "SpamReport",
                                  sub_permissions: SubPermissions.build(allow: []))
      expect(described_class.new(user.reload, SpamReport).create?).to be(false)
    end

    it "fails closed when the stored sub_permissions config is malformed or unsupported", :aggregate_failures do
      user.add_role(:single_resource_admin, SpamReport)

      [
        "'null'::jsonb",
        %q('{"version": 2, "allow": ["submit"]}'::jsonb),
        %q('{"version": 1, "allow": ["unknown"]}'::jsonb),
      ].each do |sql|
        UserRole.where(user_id: user.id).update_all("sub_permissions = #{sql}")
        expect(described_class.new(user.reload, SpamReport).create?).to be(false)
      end
    end
  end
end
