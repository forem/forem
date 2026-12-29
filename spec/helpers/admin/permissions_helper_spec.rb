require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Admin::PermissionsHelper do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  describe "#grantable_role_options_grouped" do
    it "hides platform roles and super-admin-only resources for regular admins", :aggregate_failures do
      grouped = helper.grantable_role_options_grouped(is_super_admin: false)
      all_values = grouped.flat_map { |_group, options| options.map(&:last) }

      expect(grouped.size).to eq(1)
      expect(all_values).not_to include("super_admin", "admin", "tech_admin")
      expect(all_values).to include("single_resource_admin|Billboard", "single_resource_admin|Article")
      expect(all_values).not_to include("single_resource_admin|OrganizationPageManagement",
                                        "single_resource_admin|AudienceSegment")
      expect(all_values).not_to include("community_leader_level_1", "community_leader_level_2")
    end

    it "includes platform roles and super-admin-only resources for super admins and marks configurable resources",
       :aggregate_failures do
      grouped = helper.grantable_role_options_grouped(is_super_admin: true)
      platform_values = grouped.first.last.map(&:last)
      resource_entries = grouped.last.last

      expect(platform_values).to eq(%w[super_admin admin tech_admin])
      expect(resource_entries.map(&:last)).to include("single_resource_admin|OrganizationPageManagement",
                                                      "single_resource_admin|AudienceSegment")
      billboard_entry = resource_entries.detect { |_label, value| value == "single_resource_admin|Billboard" }
      expect(billboard_entry.first).to include("Billboard Admin")
      expect(billboard_entry.first).to include("sub-permissions")
    end
  end

  describe "#assignable_role_options_for_user" do
    it "excludes roles the user already holds" do
      user.add_role(:admin)
      user.add_role(:single_resource_admin, Billboard)

      values = helper.assignable_role_options_for_user(user.reload, is_super_admin: true)
        .flat_map { |_group, options| options.map(&:last) }

      expect(values).not_to include("admin", "single_resource_admin|Billboard")
      expect(values).to include("tech_admin", "single_resource_admin|Article")
    end

    it "excludes platform roles and super-admin-only resources for non-super-admins" do
      values = helper.assignable_role_options_for_user(user.reload, is_super_admin: false)
        .flat_map { |_group, options| options.map(&:last) }

      expect(values).not_to include("super_admin", "admin", "tech_admin",
                                    "single_resource_admin|OrganizationPageManagement")
      expect(values).to include("single_resource_admin|Article")
    end
  end

  describe "#user_global_override_label" do
    it "only labels super admins as having an override for protected resource roles", :aggregate_failures do
      expect(helper.user_global_override_label([{ tier: :admin }], "OrganizationDirectory")).to be_nil
      expect(helper.user_global_override_label([{ tier: :super_admin }], "OrganizationDirectory")).to eq("Super Admin")
      expect(helper.user_global_override_label([{ tier: :admin }], "SpamReport")).to be_nil
      expect(helper.user_global_override_label([{ tier: :super_admin }], "SpamReport")).to eq("Super Admin")
      expect(helper.user_global_override_label([{ tier: :admin }], "AudienceSegment")).to eq("Admin")
      expect(helper.user_global_override_label([{ tier: :super_admin }], "AudienceSegment")).to eq("Super Admin")
      expect(helper.user_global_override_label([{ tier: :admin }], "Billboard")).to eq("Admin")
    end
  end

  describe "#user_admin_roles" do
    it "only lets super admins configure protected resource grants", :aggregate_failures do
      user.add_role(:single_resource_admin, OrganizationPageManagement)
      user.add_role(:single_resource_admin, OrganizationDirectory)
      user.add_role(:single_resource_admin, SpamReport)
      user.add_role(:single_resource_admin, AudienceSegment)
      user.add_role(:single_resource_admin, UserModeration)

      [false, true].each do |is_super_admin|
        roles = helper.user_admin_roles(user, {}, is_super_admin: is_super_admin)
        expect(roles).to include(hash_including(resource_type: "OrganizationDirectory", configurable: is_super_admin))
        expect(roles).to include(
          hash_including(resource_type: "OrganizationPageManagement", configurable: is_super_admin),
        )
        expect(roles).to include(hash_including(resource_type: "SpamReport", configurable: is_super_admin))
        expect(roles).to include(
          hash_including(resource_type: "AudienceSegment", configurable: is_super_admin, can_revoke: is_super_admin),
        )
        expect(roles).to include(
          hash_including(resource_type: "UserModeration", configurable: is_super_admin, can_revoke: is_super_admin),
        )
      end
    end

    it "lists held admin roles in privilege order and locks elevated roles for non-super-admins",
       :aggregate_failures do
      user.add_role(:super_admin)
      user.add_role(:admin)
      user.add_role(:tech_admin)
      user.add_role(:single_resource_admin, Billboard)
      user.add_role(:single_resource_admin, OrganizationPageManagement)

      sub_permissions = { [user.id, "Billboard"] => { "version" => 1, "allow" => %w[publish] } }
      roles = helper.user_admin_roles(user.reload, sub_permissions, is_super_admin: false)

      expect(roles.pluck(:value)).to eq(
        %w[super_admin admin tech_admin single_resource_admin|Billboard
           single_resource_admin|OrganizationPageManagement],
      )
      %w[super_admin admin tech_admin].each do |platform_role_name|
        platform_role = roles.detect { |r| r[:value] == platform_role_name }
        expect(platform_role[:can_revoke]).to be(false)
      end

      billboard_role = roles.detect { |r| r[:resource_type] == "Billboard" }
      expect(billboard_role[:restricted]).to be(true)
      expect(billboard_role[:configurable]).to be(true)
      expect(billboard_role[:can_revoke]).to be(true)

      org_page_role = roles.detect { |r| r[:resource_type] == "OrganizationPageManagement" }
      expect(org_page_role[:can_revoke]).to be(false)
    end

    it "allows super admins to revoke platform and super-admin-only roles", :aggregate_failures do
      user.add_role(:super_admin)
      user.add_role(:admin)
      user.add_role(:tech_admin)
      user.add_role(:single_resource_admin, OrganizationPageManagement)

      roles = helper.user_admin_roles(user.reload, {}, is_super_admin: true)

      expect(roles.all? { |r| r[:can_revoke] }).to be(true)
    end

    it "classifies present falsy stored configs as restricted and absent keys as unrestricted",
       :aggregate_failures do
      user.add_role(:single_resource_admin, Billboard)
      reloaded_user = user.reload

      [nil, false].each do |stored|
        billboard_role = helper.user_admin_roles(reloaded_user, { [user.id, "Billboard"] => stored },
                                                 is_super_admin: true)
          .detect { |r| r[:resource_type] == "Billboard" }

        expect(billboard_role).to include(
          restricted: true,
          stored_config: stored,
          label: "Billboard Admin (Restricted)",
        )
      end

      unrestricted_role = helper.user_admin_roles(reloaded_user, {}, is_super_admin: true)
        .detect { |r| r[:resource_type] == "Billboard" }

      expect(unrestricted_role).to include(
        restricted: false,
        stored_config: nil,
        label: "Billboard Admin",
      )
    end
  end
end
