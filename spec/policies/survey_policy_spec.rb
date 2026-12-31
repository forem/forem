require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe SurveyPolicy do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:policy) { described_class.new(user, Survey) }

  before { FeatureFlag.enable(:survey_drafts) }

  describe "#full_access?" do
    it "is true for admin, super_admin, unrestricted Survey resource admin, and wildcard resource admin",
       :aggregate_failures do
      admin = create(:user, :admin, :without_profile, profile_image: nil)
      super_admin = create(:user, :super_admin, :without_profile, profile_image: nil)
      unrestricted = create(:user, :without_profile, profile_image: nil)
      unrestricted.add_role(:single_resource_admin, Survey)
      wildcard = create(:user, :without_profile, profile_image: nil)
      wildcard.add_role(:single_resource_admin)

      expect(described_class.new(admin, Survey)).to be_full_access
      expect(described_class.new(super_admin, Survey)).to be_full_access
      expect(described_class.new(unrestricted, Survey)).to be_full_access
      expect(described_class.new(wildcard, Survey)).to be_full_access
    end

    it "is false for a restricted Survey resource admin" do
      user.add_role(:single_resource_admin, Survey)
      SubPermissions.update_grant(user: user, resource_type: "Survey",
                                  sub_permissions: SubPermissions.build(allow: ["manage_own_drafts"]))

      expect(policy).not_to be_full_access
    end

    it "lets global admin override a restricted Survey grant" do
      user.add_role(:admin)
      user.add_role(:single_resource_admin, Survey)
      SubPermissions.update_grant(user: user, resource_type: "Survey",
                                  sub_permissions: SubPermissions.build(allow: []))

      expect(policy).to be_full_access
    end
  end

  describe "#save?" do
    let_it_be(:restricted_user, refind: true) do
      create(:user, :without_profile, profile_image: nil).tap do |u|
        u.add_role(:single_resource_admin, Survey)
        SubPermissions.update_grant(user: u, resource_type: "Survey",
                                    sub_permissions: SubPermissions.build(allow: ["manage_own_drafts"]))
      end
    end
    let_it_be(:draft) do
      FeatureFlag.enable(:survey_drafts)
      create(:survey, draft: true, draft_author: restricted_user)
    end
    let(:user) { restricted_user }

    it "handles plain string-keyed and symbol-keyed Ruby hashes without failing open", :aggregate_failures do
      expect(policy.save?(draft, { "title" => "Updated", "active" => false, "draft" => true })).to be(true)
      expect(policy.save?(draft, { title: "Updated", active: false, draft: true })).to be(true)
      expect(policy.save?(draft, { "active" => true, "draft" => false })).to be(false)
      expect(policy.save?(draft, { "active" => true })).to be(false)
      expect(policy.save?(draft, { "draft" => false })).to be(false)
      expect(policy.save?(draft, { "active" => nil })).to be(false)
      expect(policy.save?(draft, { "active" => "" })).to be(false)
      expect(policy.save?(draft, { "draft" => nil })).to be(false)
      expect(policy.save?(draft, { "daily_email_distributions" => 10 })).to be(false)
    end

    it "fails closed when the stored sub_permissions config is malformed or unsupported", :aggregate_failures do
      [
        "'null'::jsonb",
        %q('{"version": 2, "allow": ["manage_own_drafts"]}'::jsonb),
        %q('{"version": 1, "allow": ["unknown"]}'::jsonb),
      ].each do |sql|
        UserRole.where(user_id: user.id).update_all("sub_permissions = #{sql}")
        fresh_policy = described_class.new(user.reload, Survey)

        expect(fresh_policy.create?).to be(false)
        expect(fresh_policy.save?(draft, { "title" => "Blocked" })).to be(false)
        expect(fresh_policy.visible_surveys).to be_empty
      end
    end

    it "blocks new draft creation when survey_drafts is disabled while still allowing edits to existing own drafts",
       :aggregate_failures do
      draft
      FeatureFlag.disable(:survey_drafts)

      expect(policy.create?).to be(false)
      expect(policy.save?(Survey.new, { "title" => "New" })).to be(false)
      expect(policy.save?(draft, { "title" => "Edited" })).to be(true)
    end
  end
end
