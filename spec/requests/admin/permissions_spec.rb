require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/permissions" do
  before_all { RequestStore.clear! }

  let_it_be(:super_admin, refind: true) { create(:user, :without_profile, :super_admin, profile_image: nil) }
  let_it_be(:admin_user, refind: true) { create(:user, :without_profile, :admin, profile_image: nil) }
  let_it_be(:permission_admin, refind: true) do
    create(:user, :without_profile, :single_resource_admin, resource: Permission, profile_image: nil)
  end
  let_it_be(:resource_admin, refind: true) do
    create(:user, :without_profile, :single_resource_admin, resource: Article, profile_image: nil)
  end
  let_it_be(:regular_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:target_user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  context "when the user is not an admin" do
    before do
      sign_in regular_user
    end

    it "blocks the request" do
      expect do
        get admin_permissions_path
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "GET /admin/permissions query efficiency and role rendering" do
    before do
      sign_in super_admin
    end

    it "renders all admin role types without UNION or per-user role N+1 queries" do
      target_user.add_role(:admin)
      extra_admins = [target_user]

      role_queries = []
      union_queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        sql = payload[:sql].to_s
        next if payload[:name] == "SCHEMA" || sql.include?("SAVEPOINT")

        role_queries << sql if sql.include?('FROM "roles"') && sql.include?('"users_roles"."user_id"')
        union_queries << sql if sql.include?("UNION")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_permissions_path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("@#{super_admin.username}", "Super Admin")
      expect(response.body).to include("@#{admin_user.username}", "Admin")
      expect(response.body).to include("@#{resource_admin.username}", "Article Admin")
      extra_admins.each do |extra_admin|
        expect(response.body).to include("@#{extra_admin.username}")
      end
      expect(response.body).not_to include("@#{regular_user.username}")
      expect(union_queries).to be_empty
      # 1 role check for current_user authorization + 1 batch preload for all listed @users
      expect(role_queries.size).to be <= 2
    end

    it "shows tech_admin users and supports searching and filtering by restricted role", :aggregate_failures do
      target_user.update!(name: "Tech Person", username: "tech_operator")
      target_user.add_role(:tech_admin)

      regular_user.update!(username: "bb_bot")
      regular_user.add_role(:single_resource_admin, Billboard)
      SubPermissions.update_grant(user: regular_user, resource_type: "Billboard",
                                  sub_permissions: SubPermissions.build(allow: %w[publish]))

      get admin_permissions_path, params: { search: "@tech_operator" }
      expect(response.body).to include("@tech_operator", "Tech Admin")
      expect(response.body).not_to include("@#{admin_user.username}")

      get admin_permissions_path, params: { role_filter: "restricted" }
      expect(response.body).to include("@bb_bot", "Billboard Admin (Restricted)")
      expect(response.body).not_to include("@#{resource_admin.username}")
      expect(response.body).not_to include("@#{admin_user.username}")
    end
  end

  context "when the user is a single resource admin" do
    before do
      sign_in permission_admin
      get admin_permissions_path
    end

    it "allows the request" do
      expect(response).to have_http_status(:ok)
    end
  end

  context "when the user is the wrong single resource admin" do
    before do
      sign_in resource_admin
    end

    it "blocks the request" do
      expect do
        get admin_permissions_path
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "POST /admin/permissions/grant" do
    before do
      sign_in super_admin
    end

    it "grants global and single-resource roles, strips @, logs audit entries, preserves return filters, " \
       "and rejects invalid inputs", :aggregate_failures do
      allow(Audit::Logger).to receive(:log)

      post grant_admin_permissions_path, params: { username: target_user.username, role_name: "admin" }
      expect(response).to redirect_to(admin_permissions_path)
      expect(target_user.reload.roles.pluck(:name)).to include("admin")
      expect(flash[:success]).to be_present
      expect(Audit::Logger).to have_received(:log).with(
        :internal, super_admin, hash_including("action" => "grant_role", "target_user_id" => target_user.id,
                                               "role_name" => "admin", "resource_type" => nil)
      )

      other_user = regular_user
      post grant_admin_permissions_path,
           params: {
             username: "@#{other_user.username}",
             role_name: "admin",
             return_role_filter: "admin",
             return_search: other_user.username
           }
      expect(other_user.reload.roles.pluck(:name)).to include("admin")
      expect(response).to redirect_to(admin_permissions_path(role_filter: "admin", search: other_user.username))

      post grant_admin_permissions_path,
           params: { username: target_user.username, role_name: "single_resource_admin|Event" }
      expect(response).to redirect_to(admin_permissions_path)
      expect(target_user.reload.roles.where(name: "single_resource_admin", resource_type: "Event")).to exist
      expect(flash[:success]).to be_present

      post grant_admin_permissions_path, params: { username: "does_not_exist", role_name: "admin" }
      expect(response).to redirect_to(admin_permissions_path)
      expect(flash[:error]).to be_present

      post grant_admin_permissions_path, params: { username: target_user.username, role_name: "invalid_role" }
      expect(target_user.reload.roles.pluck(:name)).not_to include("invalid_role")
      expect(flash[:error]).to be_present
    end

    it "atomically grants restricted AudienceSegment, Billboard, and SpamReport roles and rejects unknown clauses",
       :aggregate_failures do
      allow(Audit::Logger).to receive(:log)

      post grant_admin_permissions_path, params: {
        username: target_user.username,
        role_name: "single_resource_admin|AudienceSegment",
        restricted: "1",
        allow: %w[manage_own_drafts]
      }
      expect(response).to redirect_to(admin_permissions_path)
      policy = AudienceSegmentPolicy.new(target_user.reload, AudienceSegment)
      expect(policy).to be_access
      expect(policy).not_to be_full_access
      expect(target_user.administrative_access_to?(resource: Billboard)).to be(false)

      post grant_admin_permissions_path, params: {
        username: target_user.username,
        role_name: "single_resource_admin|UserModeration",
        restricted: "1",
        allow: %w[mark_spam]
      }
      expect(response).to redirect_to(admin_permissions_path)
      mod_policy = UserModerationPolicy.new(target_user.reload, :user_moderation)
      expect(mod_policy).to be_mark_spam
      expect(mod_policy).not_to be_unrestricted
      expect(target_user.administrative_access_to?(resource: Email)).to be(false)

      post grant_admin_permissions_path,
           params: {
             username: target_user.username,
             role_name: "single_resource_admin|Billboard",
             restricted: "1",
             allow: %w[publish unknown_clause]
           }
      expect(response).to redirect_to(admin_permissions_path)
      expect(flash[:error]).to include("unknown_clause")
      expect(target_user.reload.single_resource_admin_for?(Billboard)).to be(false)

      post grant_admin_permissions_path,
           params: {
             username: target_user.username,
             role_name: "single_resource_admin|Billboard",
             restricted: "1",
             allow: %w[publish]
           }
      expect(response).to redirect_to(admin_permissions_path)
      expect(flash[:success]).to be_present
      expect(target_user.reload.single_resource_admin_for?(Billboard)).to be(true)
      expect(target_user.sub_permission?(resource: Billboard, clause: "publish")).to be(true)
      expect(target_user.sub_permission?(resource: Billboard, clause: "approve")).to be(false)
      expect(Audit::Logger).to have_received(:log).with(
        :internal, anything,
        hash_including("action" => "update_sub_permissions", "target_user_id" => target_user.id,
                       "resource_type" => "Billboard")
      )

      draft_only_user = regular_user
      post grant_admin_permissions_path,
           params: {
             username: draft_only_user.username,
             role_name: "single_resource_admin|Billboard",
             restricted: "1"
           }
      expect(response).to redirect_to(admin_permissions_path)
      expect(draft_only_user.reload.single_resource_admin_for?(Billboard)).to be(true)
      expect(draft_only_user.sub_permission?(resource: Billboard, clause: "publish")).to be(false)
      expect(draft_only_user.sub_permission?(resource: Billboard, clause: "approve")).to be(false)
      expect(draft_only_user.sub_permission?(resource: Billboard, clause: "modify_approved")).to be(false)

      post grant_admin_permissions_path,
           params: { username: target_user.username, role_name: "single_resource_admin|SpamReport",
                     restricted: "1", allow: %w[submit] }
      expect(flash[:success]).to be_present
      expect(SpamReportPolicy.new(target_user.reload, SpamReport).create?).to be(true)
      sign_in target_user
      expect { get admin_reports_path }.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "DELETE /admin/permissions/revoke" do
    before do
      target_user.add_role(:admin)
      sign_in super_admin
    end

    it "revokes global and single-resource roles, logs audit entries, and rejects invalid roles", :aggregate_failures do
      delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: "admin" }
      expect(response).to redirect_to(admin_permissions_path)
      expect(target_user.reload.roles.pluck(:name)).not_to include("admin")
      expect(flash[:success]).to be_present

      target_user.add_role(:single_resource_admin, Event)
      allow(Audit::Logger).to receive(:log)
      delete revoke_admin_permissions_path,
             params: { user_id: target_user.id, role_name: "single_resource_admin|Event" }
      expect(response).to redirect_to(admin_permissions_path)
      expect(target_user.reload.roles.where(name: "single_resource_admin", resource_type: "Event")).not_to exist
      expect(flash[:success]).to be_present
      expect(Audit::Logger).to have_received(:log).with(
        :internal, super_admin, hash_including("action" => "revoke_role", "target_user_id" => target_user.id,
                                               "role_name" => "single_resource_admin", "resource_type" => "Event")
      )

      delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: "invalid_role" }
      expect(response).to redirect_to(admin_permissions_path)
      expect(flash[:error]).to be_present
    end
  end

  describe "PATCH /admin/permissions/sub_permissions" do
    let(:role_name) { "single_resource_admin|Billboard" }

    def grant_config(user)
      role = Role.find_by(name: "single_resource_admin", resource_type: "Billboard", resource_id: nil)
      UserRole.find_by(user_id: user.id, role_id: role.id).sub_permissions
    end

    before { target_user.add_role(:single_resource_admin, Billboard) }

    context "when signed in as an admin" do
      before { sign_in admin_user }

      it "hides protected resource editors and rejects updates to their grants", :aggregate_failures do
        dir_role = target_user.add_role(:single_resource_admin, OrganizationDirectory)
        seg_role = target_user.add_role(:single_resource_admin, AudienceSegment)
        target_user.add_role(:single_resource_admin, UserModeration)

        get admin_permissions_path, params: { search: target_user.username }
        expect(response.body).to include('data-testid="sub-permissions-Billboard"')
        expect(response.body).not_to include('data-testid="sub-permissions-OrganizationDirectory"')
        expect(response.body).not_to include('data-testid="sub-permissions-AudienceSegment"')
        expect(response.body).not_to include('data-testid="sub-permissions-UserModeration"')

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: "single_resource_admin|OrganizationDirectory",
                        restricted: "1", allow: %w[update_intro] }

        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:error]).to include("Only super admins")
        expect(UserRole.find_by!(user_id: target_user.id, role_id: dir_role.id).sub_permissions).to be_nil

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: "single_resource_admin|AudienceSegment",
                        restricted: "1", allow: %w[manage_own_drafts] }

        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:error]).to include("Only super admins")
        expect(UserRole.find_by!(user_id: target_user.id, role_id: seg_role.id).sub_permissions).to be_nil
      end

      it "restricts to checked clauses with an audit log, restricts to empty, and restores full access",
         :aggregate_failures do
        allow(Audit::Logger).to receive(:log)

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: role_name, restricted: "1", allow: %w[publish] }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:success]).to be_present
        expect(grant_config(target_user)).to eq({ "version" => 1, "allow" => %w[publish] })
        expect(target_user.reload.sub_permission?(resource: Billboard, clause: "approve")).to be(false)
        expect(Audit::Logger).to have_received(:log).with(
          :internal, anything, hash_including("action" => "update_sub_permissions", "target_user_id" => target_user.id)
        )

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: role_name, restricted: "1" }
        expect(grant_config(target_user)).to eq({ "version" => 1, "allow" => [] })

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: role_name, restricted: "0", allow: %w[publish] }
        expect(grant_config(target_user)).to be_nil
      end

      it "refuses invalid clauses, unsupported resources, bad roles or users, and an invalid mode, " \
         "and ignores malformed allow", :aggregate_failures do
        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: role_name, restricted: "1", allow: %w[publish everything] }
        expect(flash[:error]).to include("everything")
        expect(grant_config(target_user)).to be_nil

        target_user.add_role(:single_resource_admin, Article)
        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: "single_resource_admin|Article", restricted: "1" }
        expect(flash[:error]).to be_present

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: "admin", restricted: "1" }
        expect(flash[:error]).to be_present

        patch sub_permissions_admin_permissions_path,
              params: { user_id: 0, role_name: role_name, restricted: "1" }
        expect(flash[:error]).to be_present
        expect(grant_config(target_user)).to be_nil

        patch sub_permissions_admin_permissions_path,
              params: { user_id: regular_user.id, role_name: role_name, restricted: "1" }
        expect(flash[:error]).to be_present

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: role_name, restricted: "1", allow: { "0" => "publish" } }
        expect(grant_config(target_user)).to eq({ "version" => 1, "allow" => [] })

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: role_name, restricted: "", allow: %w[publish] }
        expect(flash[:error]).to be_present
        expect(grant_config(target_user)).to eq({ "version" => 1, "allow" => [] })
      end

      it "shows an unreadable future-version config as restricted and keeps it restricted on save",
         :aggregate_failures do
        UserRole.where(user_id: target_user.id)
          .update_all(%q(sub_permissions = '{"version": 2, "allow": ["approve"]}'::jsonb))
        get admin_permissions_path, params: { search: target_user.username }

        form = Nokogiri::HTML(response.body).css("form").detect do |candidate|
          candidate.at_css("input[name='user_id'][value='#{target_user.id}']")
        end

        expect(response.body).to include("Billboard Admin (Restricted)")
        expect(form.at_css("input[name='restricted'][value='1']")["checked"]).to be_present
        expect(form.at_css("input[name='restricted'][value='0']")["checked"]).to be_nil
        expect(form.css("input[name='allow[]'][checked]")).to be_empty

        patch sub_permissions_admin_permissions_path,
              params: { user_id: target_user.id, role_name: role_name, restricted: "1" }

        expect(grant_config(target_user)).to eq({ "version" => 1, "allow" => [] })
        expect(target_user.reload.sub_permission?(resource: Billboard, clause: "approve")).to be(false)
      end

      it "renders one editor only for class-wide Billboard grants and reflects checked sub-permissions",
         :aggregate_failures do
        billboard = create(:billboard, organization: nil)
        record_admin = regular_user
        record_admin.add_role(:single_resource_admin, billboard)
        target_user.add_role(:single_resource_admin, billboard)
        SubPermissions.update_grant(user: target_user, resource_type: "Billboard",
                                    sub_permissions: SubPermissions.build(allow: %w[publish]))

        get admin_permissions_path
        doc = Nokogiri::HTML(response.body)

        record_row = doc.at_css("[data-testid='permission-member-row-#{record_admin.id}']")
        expect(record_row).to be_present
        expect(record_row.css("[data-testid='sub-permissions-Billboard']")).to be_empty

        target_row = doc.at_css("[data-testid='permission-member-row-#{target_user.id}']")
        expect(target_row.css("[data-testid='sub-permissions-Billboard']").size).to eq(1)
        expect(target_row.css("#allow_#{target_user.id}_Billboard_approve").size).to eq(1)
        expect(response.body).to include("Billboard Admin (Restricted)")
        expect(response.body).to include("data-testid=\"sub-permissions-Billboard\"")
        expect(response.body).to match(/id="allow_#{target_user.id}_Billboard_publish"[^>]*checked/)
        expect(response.body).not_to match(/id="allow_#{target_user.id}_Billboard_approve"[^>]*checked/)
      end
    end

    context "when signed in as a restricted Billboard admin" do
      before do
        regular_user.add_role(:single_resource_admin, Billboard)
        SubPermissions.update_grant(user: regular_user, resource_type: "Billboard",
                                    sub_permissions: SubPermissions.build(allow: []))
        sign_in regular_user
      end

      it "cannot reach the permissions page to lift its own restriction" do
        expect do
          patch sub_permissions_admin_permissions_path,
                params: { user_id: target_user.id, role_name: role_name, restricted: "0" }
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "protected resource admin roles" do
    # Full 5-resource/malformed-name matrix lives in spec/controllers/admin/permissions_controller_spec.rb.
    let(:protected_resource) { OrganizationPageManagement }

    def protected_role(user, resource)
      user.reload.roles.where(name: "single_resource_admin", resource_type: resource.name)
    end

    context "when signed in as an admin who is not a super admin" do
      before { sign_in admin_user }

      it "refuses to grant or revoke protected roles while still revoking unrelated roles", :aggregate_failures do
        role_name = "single_resource_admin|#{protected_resource.name}"
        post grant_admin_permissions_path, params: { username: target_user.username, role_name: role_name }
        expect(response).to redirect_to(admin_permissions_path)
        expect(protected_role(target_user, protected_resource)).not_to exist
        expect(flash[:error]).to be_present

        target_user.add_role(:single_resource_admin, protected_resource)
        delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: role_name }
        expect(protected_role(target_user, protected_resource)).to exist
        expect(flash[:error]).to be_present
        target_user.remove_role(:single_resource_admin, protected_resource)

        noncanonical = "single_resource_admin|::#{protected_resource.name}"
        post grant_admin_permissions_path, params: { username: target_user.username, role_name: noncanonical }
        expect(protected_role(target_user, protected_resource)).not_to exist
        expect(flash[:error]).to be_present

        target_user.add_role(:single_resource_admin, protected_resource)
        [noncanonical, "single_resource_admin"].each do |attempt|
          delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: attempt }
          expect(protected_role(target_user, protected_resource)).to exist
          expect(flash[:error]).to be_present
        end

        target_user.add_role(:single_resource_admin, Event)
        delete revoke_admin_permissions_path,
               params: { user_id: target_user.id, role_name: "single_resource_admin|Event" }
        expect(target_user.reload.roles.where(name: "single_resource_admin", resource_type: "Event")).not_to exist
        expect(protected_role(target_user, protected_resource)).to exist
        expect(flash[:success]).to be_present
      end
    end

    context "when signed in as a Permission resource admin" do
      before { sign_in permission_admin }

      it "refuses to grant or revoke protected roles, including via noncanonical or unscoped names",
         :aggregate_failures do
        role_name = "single_resource_admin|#{protected_resource.name}"
        post grant_admin_permissions_path, params: { username: target_user.username, role_name: role_name }
        expect(protected_role(target_user, protected_resource)).not_to exist

        target_user.add_role(:single_resource_admin, protected_resource)
        delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: role_name }
        expect(protected_role(target_user, protected_resource)).to exist
        expect(flash[:error]).to be_present
        target_user.remove_role(:single_resource_admin, protected_resource)

        noncanonical = "single_resource_admin|::#{protected_resource.name}"
        post grant_admin_permissions_path, params: { username: target_user.username, role_name: noncanonical }
        expect(protected_role(target_user, protected_resource)).not_to exist

        target_user.add_role(:single_resource_admin, protected_resource)
        [noncanonical, "single_resource_admin"].each do |attempt|
          delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: attempt }
          expect(protected_role(target_user, protected_resource)).to exist
          expect(flash[:error]).to be_present
        end
      end
    end

    context "when signed in as a super admin" do
      before { sign_in super_admin }

      it "grants and revokes protected roles, including via noncanonical names", :aggregate_failures do
        role_name = "single_resource_admin|#{protected_resource.name}"
        post grant_admin_permissions_path, params: { username: target_user.username, role_name: role_name }
        expect(protected_role(target_user, protected_resource)).to exist

        delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: role_name }
        expect(protected_role(target_user, protected_resource)).not_to exist

        noncanonical = "single_resource_admin|::#{protected_resource.name}"
        post grant_admin_permissions_path, params: { username: target_user.username, role_name: noncanonical }
        expect(protected_role(target_user, protected_resource)).to exist

        delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: noncanonical }
        expect(protected_role(target_user, protected_resource)).not_to exist
      end
    end
  end

  describe "global platform admin roles (super_admin, admin, tech_admin)" do
    # Full 3-role platform matrix lives in spec/controllers/admin/permissions_controller_spec.rb.
    context "when signed in as a regular admin who is not a super admin" do
      let(:regular_admin) { admin_user }

      before { sign_in regular_admin }

      it "refuses to grant or revoke platform roles, hides them from the index, " \
         "and still manages ordinary resource roles", :aggregate_failures do
        super_admin_target = super_admin
        super_admin_target.add_role(:admin)
        super_admin_target.add_role(:tech_admin)

        get admin_permissions_path
        doc = Nokogiri::HTML(response.body)

        option_values = doc.css("select[name='role_name'] option").pluck("value")
        expect(option_values).not_to include("super_admin", "admin", "tech_admin")
        expect(option_values).to include("single_resource_admin|Event")

        revoke_actions = doc.css("form.admin-role-pill__revoke-form").pluck("action")
        expect(revoke_actions.none? { |action| action.include?("role_name=super_admin") }).to be(true)
        expect(revoke_actions.none? { |action| action.include?("role_name=admin") }).to be(true)
        expect(revoke_actions.none? { |action| action.include?("role_name=tech_admin") }).to be(true)

        post grant_admin_permissions_path, params: { username: regular_admin.username, role_name: "super_admin" }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:error]).to include("Only super admins")

        post grant_admin_permissions_path, params: { username: target_user.username, role_name: "super_admin" }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:error]).to include("Only super admins")
        expect(target_user.reload.roles.where(name: "super_admin")).not_to exist

        delete revoke_admin_permissions_path, params: { user_id: super_admin_target.id, role_name: "super_admin" }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:error]).to include("Only super admins")
        expect(super_admin_target.reload.roles.where(name: "super_admin")).to exist

        expect(regular_admin.reload.super_admin?).to be(false)
        expect(regular_admin.tech_admin?).to be(false)

        post grant_admin_permissions_path,
             params: { username: target_user.username, role_name: "single_resource_admin|Event" }
        expect(target_user.reload.single_resource_admin_for?(Event)).to be(true)

        delete revoke_admin_permissions_path,
               params: { user_id: target_user.id, role_name: "single_resource_admin|Event" }
        expect(target_user.reload.single_resource_admin_for?(Event)).to be(false)
      end

      it "grants and updates restricted Event sub-permissions", :aggregate_failures do
        post grant_admin_permissions_path,
             params: {
               username: target_user.username,
               role_name: "single_resource_admin|Event",
               restricted: "1",
               allow: %w[publish elevate]
             }
        expect(response).to redirect_to(admin_permissions_path)
        expect(target_user.reload.sub_permission?(resource: Event, clause: :publish)).to be(true)
        expect(target_user.sub_permission?(resource: Event, clause: :elevate)).to be(true)
        expect(target_user.sub_permission?(resource: Event, clause: :delete)).to be(false)
        expect(target_user.sub_permission?(resource: Event, clause: :broadcast)).to be(false)

        patch sub_permissions_admin_permissions_path,
              params: {
                user_id: target_user.id,
                role_name: "single_resource_admin|Event",
                restricted: "1",
                allow: %w[broadcast view_signups]
              }
        expect(response).to redirect_to(admin_permissions_path)
        expect(target_user.reload.sub_permission?(resource: Event, clause: :publish)).to be(false)
        expect(target_user.sub_permission?(resource: Event, clause: :broadcast)).to be(true)
        expect(target_user.sub_permission?(resource: Event, clause: :view_signups)).to be(true)
      end
    end

    context "when signed in as a Permission resource admin" do
      before { sign_in permission_admin }

      it "refuses to grant or revoke super_admin", :aggregate_failures do
        super_admin_target = super_admin

        post grant_admin_permissions_path, params: { username: permission_admin.username, role_name: "super_admin" }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:error]).to include("Only super admins")
        expect(permission_admin.reload.roles.where(name: "super_admin")).not_to exist

        post grant_admin_permissions_path, params: { username: target_user.username, role_name: "super_admin" }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:error]).to include("Only super admins")
        expect(target_user.reload.roles.where(name: "super_admin")).not_to exist

        delete revoke_admin_permissions_path, params: { user_id: super_admin_target.id, role_name: "super_admin" }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:error]).to include("Only super admins")
        expect(super_admin_target.reload.roles.where(name: "super_admin")).to exist
      end
    end

    context "when signed in as a super admin" do
      before { sign_in super_admin }

      it "grants and revokes tech_admin", :aggregate_failures do
        post grant_admin_permissions_path, params: { username: target_user.username, role_name: "tech_admin" }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:success]).to be_present
        expect(target_user.reload.roles.where(name: "tech_admin")).to exist

        delete revoke_admin_permissions_path, params: { user_id: target_user.id, role_name: "tech_admin" }
        expect(response).to redirect_to(admin_permissions_path)
        expect(flash[:success]).to be_present
        expect(target_user.reload.roles.where(name: "tech_admin")).not_to exist
      end
    end
  end
end
