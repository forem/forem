require "rails_helper"

RSpec.describe FlagAppealPolicy, type: :policy do
  let(:user) { create(:user) }

  describe "#index?, #show?, #reject?, and #approve?" do
    it "denies ordinary and nil users", :aggregate_failures do
      expect { described_class.new(nil, :flag_appeal) }.to raise_error(ApplicationPolicy::UserRequiredError)
      %i[index? show? reject? approve?].each do |action|
        expect(described_class.new(user, :flag_appeal).public_send(action)).to be(false)
      end
    end

    it "allows admin, super_admin, and unrestricted FlagAppeal grants everywhere", :aggregate_failures do
      admin = create(:user, :admin)
      super_admin = create(:user, :super_admin)
      unrestricted = create(:user, :single_resource_admin, resource: FlagAppeal)

      [admin, super_admin, unrestricted].each do |actor|
        policy = described_class.new(actor, :flag_appeal)
        expect(policy.index?).to be(true)
        expect(policy.show?).to be(true)
        expect(policy.reject?).to be(true)
        expect(policy.approve?).to be(true)
        expect(policy.unrestricted?).to be(true)
      end
    end

    it "isolates reject and approve clauses and blocks browsing for restricted grants", :aggregate_failures do
      user.add_role(:single_resource_admin, FlagAppeal)
      SubPermissions.update_grant(
        user: user,
        resource_type: "FlagAppeal",
        sub_permissions: SubPermissions.build(allow: %w[reject]),
      )

      policy = described_class.new(user, :flag_appeal)
      expect(policy.index?).to be(false)
      expect(policy.show?).to be(false)
      expect(policy.reject?).to be(true)
      expect(policy.approve?).to be(false)

      SubPermissions.update_grant(
        user: user,
        resource_type: "FlagAppeal",
        sub_permissions: SubPermissions.build(allow: %w[approve]),
      )

      policy = described_class.new(user, :flag_appeal)
      expect(policy.index?).to be(false)
      expect(policy.show?).to be(false)
      expect(policy.reject?).to be(false)
      expect(policy.approve?).to be(true)
    end

    it "fails closed when caller is suspended or has empty allow", :aggregate_failures do
      user.add_role(:single_resource_admin, FlagAppeal)
      SubPermissions.update_grant(
        user: user,
        resource_type: "FlagAppeal",
        sub_permissions: SubPermissions.build(allow: []),
      )
      expect(described_class.new(user, :flag_appeal).reject?).to be(false)
      expect(described_class.new(user, :flag_appeal).approve?).to be(false)

      SubPermissions.update_grant(
        user: user,
        resource_type: "FlagAppeal",
        sub_permissions: SubPermissions.build(allow: %w[reject approve]),
      )
      user.add_role(:suspended)
      expect(described_class.new(user, :flag_appeal).reject?).to be(false)
      expect(described_class.new(user, :flag_appeal).approve?).to be(false)
    end
  end
end
