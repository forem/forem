require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Admin::PermissionsController do
  include Devise::Test::ControllerHelpers

  before_all { RequestStore.clear! }

  let_it_be(:super_admin, refind: true) { create(:user, :without_profile, :super_admin, profile_image: nil) }
  let_it_be(:admin_user, refind: true) { create(:user, :without_profile, :admin, profile_image: nil) }
  let_it_be(:target_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  it "restricts all protected resources, unscoped names, and platform roles to super admins", :aggregate_failures do
    protected_types = Constants::Role::SUPER_ADMIN_ONLY_GRANT_RESOURCE_TYPES
    blank_types = [nil, ""]
    platform_roles = %w[super_admin admin tech_admin]
    sra = SubPermissions::ROLE_NAME
    expect(protected_types).to match_array(
      %w[OrganizationPageManagement OrganizationDirectory SpamReport AudienceSegment UserModeration],
    )
    [[instance_double(User, super_admin?: false), false],
     [instance_double(User, super_admin?: true), true]].each do |actor, expected|
      allow(controller).to receive(:current_user).and_return(actor)
      protected_types.each do |type|
        klass = controller.__send__(:resolve_resource_class, type)
        prefixed_klass = controller.__send__(:resolve_resource_class, "::#{type}")
        expect(prefixed_klass).to eq(klass)
        expect(controller.__send__(:assignable?, sra, type, klass)).to be(expected)
        expect(controller.__send__(:assignable?, sra, "::#{type}", prefixed_klass)).to be(expected)
        expect(controller.__send__(:assignable?, sra, "::#{type}", nil)).to be(expected)
      end
      blank_types.each { |t| expect(controller.__send__(:assignable?, sra, t, nil)).to be(expected) }
      platform_roles.each { |r| expect(controller.__send__(:assignable?, r, nil, nil)).to be(expected) }
      expect(controller.__send__(:assignable?, sra, "Event", Event)).to be(true)
      expect(controller.__send__(:assignable?, sra, "Billboard", Billboard)).to be(true)
    end
    platform_roles.each { |r| expect(controller.__send__(:valid_role_target?, r, nil)).to be(true) }
    expect(controller.__send__(:valid_role_target?, "invalid_role", nil)).to be(false)
    expect(controller.__send__(:resolve_resource_class, "NonExistentResource")).to be_nil
    expect(controller.__send__(:valid_role_target?, sra, nil)).to be(false)
    expect(controller.__send__(:valid_role_target?, sra, Event)).to be(true)
  end

  it "filters GET #index by search, restricted grants, and resource type", :aggregate_failures do
    sign_in super_admin
    target_user.update!(name: "Tech Person", username: "tech_operator")
    target_user.add_role(:tech_admin)
    admin_user.add_role(:single_resource_admin, Article)
    other_user.update!(username: "bb_bot")
    other_user.add_role(:single_resource_admin, Billboard)
    SubPermissions.update_grant(user: other_user, resource_type: "Billboard",
                                sub_permissions: SubPermissions.build(allow: %w[publish]))
    get :index, params: { search: "@tech_operator" }
    expect(assigns(:users)).to contain_exactly(target_user)
    get :index, params: { role_filter: "restricted" }
    expect(assigns(:users)).to contain_exactly(other_user)
    get :index, params: { role_filter: "single_resource_admin", resource_filter: "Article" }
    expect(assigns(:users)).to contain_exactly(admin_user)
  end

  it "rejects protected UserModeration grants, invalid modes, malformed revokes, and unreadable JSONB configs",
     :aggregate_failures do
    role_name = "single_resource_admin|Billboard"
    bb_role = target_user.add_role(:single_resource_admin, Billboard)
    mod_role = target_user.add_role(:single_resource_admin, UserModeration)
    grant_for = ->(role) { UserRole.find_by!(user_id: target_user.id, role_id: role.id).sub_permissions }
    sign_in admin_user
    patch :sub_permissions, params: { user_id: target_user.id, role_name: "single_resource_admin|UserModeration",
                                      restricted: "1", allow: %w[mark_spam] }
    expect(flash[:error]).to include("Only super admins")
    expect(grant_for.call(mod_role)).to be_nil
    target_user.add_role(:single_resource_admin, OrganizationPageManagement)
    %w[single_resource_admin| single_resource_admin|NonExistentResource].each do |attempt|
      delete :revoke, params: { user_id: target_user.id, role_name: attempt }
      expect(flash[:error]).to be_present
      expect(target_user.reload.single_resource_admin_for?(OrganizationPageManagement)).to be(true)
    end
    SubPermissions.update_grant(user: target_user, resource_type: "Billboard",
                                sub_permissions: SubPermissions.build(allow: []))
    [nil, "", "true", "restricted"].each do |mode|
      params = { user_id: target_user.id, role_name: role_name, allow: %w[publish], restricted: mode }.compact
      patch :sub_permissions, params: params
      expect(flash[:error]).to be_present
      expect(grant_for.call(bb_role)).to eq({ "version" => 1, "allow" => [] })
    end
    [
      ["'null'::jsonb", nil],
      ["'false'::jsonb", false],
      [%q('{"version": 2, "allow": ["approve"]}'::jsonb), { "version" => 2, "allow" => %w[approve] }],
    ].each do |sql, expected_stored|
      UserRole.where(user_id: target_user.id, role_id: bb_role.id).update_all("sub_permissions = #{sql}")
      get :index
      expect(assigns(:sub_permissions)).to have_key([target_user.id, "Billboard"])
      expect(assigns(:sub_permissions)[[target_user.id, "Billboard"]]).to eq(expected_stored)
      patch :sub_permissions, params: { user_id: target_user.id, role_name: role_name, restricted: "1" }
      expect(grant_for.call(bb_role)).to eq({ "version" => 1, "allow" => [] })
      expect(target_user.reload.sub_permission?(resource: Billboard, clause: "approve")).to be(false)
    end
  end
end
