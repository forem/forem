require "rails_helper"

RSpec.describe Moderator::ManageActivityAndRoles do
  describe "#handle_user_status for Resource Admin roles" do
    let(:super_admin) { create(:user, :super_admin) }
    let(:target_user) { create(:user, :suspended) }

    it "fails closed on an unknown resource admin role without removing negative roles or granting global access",
       :aggregate_failures do
      manager = described_class.new(admin: super_admin, user: target_user, user_params: {})

      expect do
        manager.handle_user_status("Resource Admin: NonExistentResource", nil)
      end.to raise_error(ArgumentError, /Unknown resource admin role/)

      target_user.reload
      expect(target_user.suspended?).to be(true)
      expect(target_user.roles.where(name: SubPermissions::ROLE_NAME)).to be_empty
    end
  end
end
