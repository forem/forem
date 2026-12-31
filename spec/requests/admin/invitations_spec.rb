require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/member_manager/invitations" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:invited_user, refind: true) { create(:user, :without_profile, profile_image: nil, registered: false) }

  before do
    sign_in(admin)
    allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
  end

  describe "GET /admin/member_manager/invitations" do
    it "renders invited users and selects only required columns without DISTINCT on users", :aggregate_failures do
      user_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        next if payload[:name] == "SCHEMA" || sql.exclude?('"registered"')

        user_queries << sql
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_invitations_path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(invited_user.username, invited_user.email)
      expect(user_queries).not_to include(a_string_matching(/DISTINCT/i))
      expect(user_queries).not_to include(a_string_matching(/SELECT "users"\.\*/i))
      expected_select = 'SELECT "users"."id", "users"."username", "users"."name", ' \
                        '"users"."email", "users"."profile_image", "users"."created_at"'
      expect(user_queries).to include(a_string_including(expected_select))
    end

    it "filters invited users by search query and excludes registered users" do
      matching_invited = create(:user, :without_profile, profile_image: nil, registered: false,
                                                         username: "pending_invite_match")
      other_invited = create(:user, :without_profile, profile_image: nil, registered: false,
                                                      username: "unrelated_invite_member")
      registered_match = create(:user, :without_profile, profile_image: nil, registered: true,
                                                         username: "pending_invite_registered")

      get admin_invitations_path, params: { search: "pending_invite" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(matching_invited.username)
      expect(response.body).not_to include(other_invited.username)
      expect(response.body).not_to include(registered_match.username)
    end

    it "filters invited users by role subquery without duplicating multi-resource role holders" do
      tag_a = create(:tag, name: "invitetaga")
      tag_b = create(:tag, name: "invitetagb")
      mod_invited = create(:user, :without_profile, profile_image: nil, registered: false,
                                                    username: "mod_invited_member")
      mod_invited.add_role(:tag_moderator, tag_a)
      mod_invited.add_role(:tag_moderator, tag_b)
      plain_invited = create(:user, :without_profile, profile_image: nil, registered: false,
                                                      username: "plain_invited_member")
      plain_invited.add_role(:trusted)

      get admin_invitations_path, params: { role: "tag_moderator", roles: ["Trusted"] }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(mod_invited.username)
      expect(response.body).not_to include(plain_invited.username)
      expect(response.body.scan("id=\"#{mod_invited.id}-action-dropdown-btn-large\"").size).to eq(1)
    end
  end

  describe "GET /admin/member_manager/invitations/new" do
    it "renders to appropriate page" do
      get new_admin_invitation_path
      expect(response.body).to include("Email")
    end
  end

  describe "POST /admin/member_manager/invitations" do
    it "creates a new invitation and enqueues an invitation email", :aggregate_failures do
      email = "hey#{rand(1000)}@email.co"

      expect do
        assert_enqueued_with(job: Devise.mailer.delivery_job) do
          post admin_invitations_path, params: { user: { email: email } }
        end
      end.to change(User, :count).by(1)

      expect(User.order(:id).last).to have_attributes(email: email, registered: false)
      expect(enqueued_jobs.first[:args]).to match(array_including("invitation_instructions"))
    end

    it "enqueues an invitation email to be sent with custom subject", :aggregate_failures do
      allow(DeviseMailer).to receive(:invitation_instructions).and_call_original

      assert_enqueued_with(job: Devise.mailer.delivery_job) do
        user_params = { email: "hey#{rand(1000)}@email.co",
                        custom_invite_subject: "Custom Subject!",
                        custom_invite_message: "**Custom message**",
                        custom_invite_footnote: "Custom footnote" }
        post admin_invitations_path, params: { user: user_params }
      end

      expect(DeviseMailer).to have_received(:invitation_instructions) do |_user, _token, args|
        expect(args).to include(
          custom_invite_subject: "Custom Subject!",
          custom_invite_message: "**Custom message**",
        )
      end
      expect(enqueued_jobs.first[:args]).to match(array_including("invitation_instructions"))
    end

    it "does not create an invitation if a user with that email exists" do
      expect do
        post admin_invitations_path,
             params: { user: { email: admin.email } }
      end.not_to change(User, :count)
      expect(admin.reload.registered).to be true
      expect(flash[:error].present?).to be true
    end
  end

  describe "POST /admin/member_manager/invitations/:id/resend" do
    it "enqueues an invitation email to be resent" do
      assert_enqueued_with(job: Devise.mailer.delivery_job) do
        post resend_admin_invitation_path(invited_user.id)
      end
      expect(enqueued_jobs.last[:args]).to match(array_including("invitation_instructions"))
    end
  end

  describe "DELETE /admin/member_manager/invitations" do
    it "deletes the invitation" do
      expect do
        delete admin_invitation_path(invited_user.id)
      end.to change(User, :count).by(-1)
      expect(response.body).to redirect_to admin_invitations_path
    end
  end
end
