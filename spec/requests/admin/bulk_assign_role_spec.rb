require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Admin::BulkAssignRole" do
  let_it_be(:admin, refind: true) do
    RequestStore.clear!
    create(:user, :super_admin, :without_profile, profile_image: nil)
  end
  let_it_be(:user1, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user3, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:usernames_string) { "#{user1.username}, #{user2.username}, #{user3.username}" }
  let(:role) { "Trusted" }
  let(:note_for_current_role) { "Assigned Trusted role" }
  let(:extra_space_usernames_string) { "#{user1.username},  #{user2.username},  #{user3.username}" }
  let(:invalid_role) { "Invalid Role" }

  describe "POST /admin/member_manager/bulk_assign_role" do
    before do
      sign_in admin
    end

    it "adds trusted role successfully and records successful AuditLogs", :aggregate_failures do
      params = { usernames: usernames_string, role: role, note_for_current_role: note_for_current_role }
      post admin_bulk_assign_role_path, params: params

      expect(response).to redirect_to(admin_bulk_assign_role_index_path)
      expect(flash[:success]).to eq(I18n.t("admin.bulk_assign_role_controller.success_message"))

      expect(user1.roles.count).to eq(1)
      expect(user1.roles.last.name).to eq(role.downcase)

      expect(user2.roles.count).to eq(1)
      expect(user2.roles.last.name).to eq(role.downcase)

      expect(user3.roles.count).to eq(1)
      expect(user3.roles.last.name).to eq(role.downcase)

      logs = AuditLog.last(3)
      expect(logs[0].category).to eq("admin.bulk_assign_role.add_role")
      expect(logs[0].user).to eq(admin)

      expect(logs[0].data["username"]).to eq(user1.username)
      expect(logs[0].data["user_action_status"]).to eq("role_applied_successfully")

      expect(logs[1].data["username"]).to eq(user2.username)
      expect(logs[1].data["user_action_status"]).to eq("role_applied_successfully")

      expect(logs[2].data["username"]).to eq(user3.username)
      expect(logs[2].data["user_action_status"]).to eq("role_applied_successfully")
    end

    it "adds role with extra whitespace in usernames" do
      params = { usernames: extra_space_usernames_string, role: role, note_for_current_role: note_for_current_role }
      post admin_bulk_assign_role_path, params: params

      expect(user1.roles.count).to eq(1)
      expect(user1.roles.last.name).to eq(role.downcase)

      expect(user2.roles.count).to eq(1)
      expect(user2.roles.last.name).to eq(role.downcase)

      expect(user3.roles.count).to eq(1)
      expect(user3.roles.last.name).to eq(role.downcase)
    end

    it "shows error if role is blank" do
      params = { usernames: usernames_string, note_for_current_role: note_for_current_role }
      post admin_bulk_assign_role_path, params: params

      expect(response).to redirect_to(admin_bulk_assign_role_index_path)
      expect(flash[:danger]).to eq(I18n.t("admin.bulk_assign_role_controller.role_blank"))

      expect(user1.roles.count).to eq(0)
      expect(user2.roles.count).to eq(0)
      expect(user3.roles.count).to eq(0)
    end

    it "adds default note if user input is empty" do
      params = { usernames: usernames_string, role: role }
      post admin_bulk_assign_role_path, params: params

      expect(user1.notes.last.content).to eq(I18n.t("admin.bulk_assign_role_controller.role_assigment", role: role))
    end

    it "adds role to valid usernames only and creates user_not_found AuditLog" do
      invalid_username = "invalidusername"
      params = { usernames: "#{user1.username}, #{user2.username}, #{invalid_username}", role: role,
                 note_for_current_role: note_for_current_role }
      post admin_bulk_assign_role_path, params: params

      expect(user1.roles.count).to eq(1)
      expect(user1.roles.last.name).to eq(role.downcase)

      expect(user2.roles.count).to eq(1)
      expect(user2.roles.last.name).to eq(role.downcase)

      log = AuditLog.last
      expect(log.data["role"]).to eq(role)
      expect(log.data["username"]).to eq(invalid_username)
      expect(log.data["user_action_status"]).to eq("user_not_found")
    end

    it "adds role already applied AuditLog" do
      params = { usernames: user1.username.to_s, role: role, note_for_current_role: note_for_current_role }
      post admin_bulk_assign_role_path, params: params

      # Adding the role again to trigger the "user_already_has_the_role" AuditLog.
      post admin_bulk_assign_role_path, params: params

      log = AuditLog.last
      expect(log.data["role"]).to eq(role)
      expect(log.data["username"]).to eq(user1.username)
      expect(log.data["user_action_status"]).to eq("user_already_has_the_role")
    end

    it "allows a regular admin to bulk-assign Community Leader Level 1 and logs duplicate assignments" do
      sign_in create(:user, :admin, :without_profile, profile_image: nil)
      params = {
        usernames: user1.username,
        role: "Community Leader Level 1",
        note_for_current_role: "Assigning L1 curator"
      }

      post admin_bulk_assign_role_path, params: params
      expect(user1.reload.community_leader_level_1?).to be(true)
      expect(AuditLog.last.data["user_action_status"]).to eq("role_applied_successfully")

      post admin_bulk_assign_role_path, params: params
      expect(AuditLog.last.data["user_action_status"]).to eq("user_already_has_the_role")
    end
  end
end
