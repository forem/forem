require "rails_helper"

RSpec.describe SubforemPolicy do
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:super_admin) { create(:user, :without_profile, :super_admin, profile_image: nil) }
  let(:super_moderator) { create(:user, :without_profile, :super_moderator, profile_image: nil) }
  let(:subforem) { create(:subforem, domain: "test-policy.com") }
  let(:policy) { described_class.new(user, subforem) }

  describe "#index? and #admin?" do
    it "grants index? to super_admins and subforem moderators, and admin? only to super_admins",
       :aggregate_failures do
      admin_policy = described_class.new(super_admin, subforem)
      expect(admin_policy.index?).to be true
      expect(admin_policy.admin?).to be true

      expect(policy.index?).to be false
      expect(policy.admin?).to be false

      user.add_role(:subforem_moderator, create(:subforem, domain: "test-moderator.com"))
      expect(described_class.new(user, subforem).index?).to be true
      expect(described_class.new(user, subforem).admin?).to be false
    end
  end

  describe "management permission matrix across all subforem actions" do
    let(:management_actions) do
      %i[
        edit? update? add_tag? remove_tag?
        create_navigation_link? update_navigation_link? destroy_navigation_link?
        create_page? update_page? destroy_page?
      ]
    end

    it "grants all management actions and show? to super_admin and own subforem_moderator", :aggregate_failures do
      admin_policy = described_class.new(super_admin, subforem)
      expect(admin_policy.show?).to be true
      management_actions.each { |action| expect(admin_policy.public_send(action)).to be true }

      user.add_role(:subforem_moderator, subforem)
      mod_policy = described_class.new(user, subforem)
      expect(mod_policy.show?).to be true
      management_actions.each { |action| expect(mod_policy.public_send(action)).to be true }
    end

    it "grants all management actions (but not show?) to super_moderator", :aggregate_failures do
      super_mod_policy = described_class.new(super_moderator, subforem)
      expect(super_mod_policy.show?).to be false
      management_actions.each { |action| expect(super_mod_policy.public_send(action)).to be true }
    end

    it "denies all management actions and show? to regular users and moderators of another subforem",
       :aggregate_failures do
      expect(policy.show?).to be false
      management_actions.each { |action| expect(policy.public_send(action)).to be false }

      other_subforem = create(:subforem, domain: "other-policy.com")
      user.add_role(:subforem_moderator, other_subforem)
      other_mod_policy = described_class.new(user, subforem)
      expect(other_mod_policy.show?).to be false
      management_actions.each { |action| expect(other_mod_policy.public_send(action)).to be false }
    end
  end
end
