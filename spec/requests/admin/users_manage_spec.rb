require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Admin::Users" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) do
    create(:user, :without_profile, profile_image: nil, twitter_username: nil, old_username: "username")
  end
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil, twitter_username: "Twitter") }
  let_it_be(:user3, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization) }
  let(:article) { create(:article, user: user) }
  let(:article2) { create(:article, user: user2) }

  before do
    allow(ForemInstance).to receive(:smtp_enabled?).and_return(true)
    sign_in super_admin
  end

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if %i[user article].include?(name)

    super
  end

  # Detailed merge deduplication (reactions, follows, mentions, badges, comments, slugs)
  # lives in spec/services/moderator/merge_user_spec.rb.
  context "when merging users" do
    it "merges content, identities, github repos, and social usernames, and enqueues duplicate user deletion",
       :aggregate_failures do
      omniauth_mock_twitter_payload
      omniauth_mock_github_payload
      create(:identity, user: user, provider: "twitter")
      deleted_user_identity = create(:identity, user: user2)
      create(:comment, commentable: article, user: user2)
      article2
      GithubRepo.create!(name: Faker::Book.title, user_id: user2.id, github_id_code: rand(1000),
                         url: Faker::Internet.url)

      expected_articles_count = user.articles.count + user2.articles.count
      expected_comments_count = user.comments.count + user2.comments.count

      sidekiq_assert_enqueued_with(job: Users::DeleteWorker, args: [user2.id, true, "merge"]) do
        post merge_admin_user_path(user.id), params: { user: { merge_user_id: user2.id } }
      end

      expect(user.comments.count).to eq(expected_comments_count)
      expect(user.articles.count).to eq(expected_articles_count)
      expect(user.github_repos.any?).to be true
      expect(user.identities.count).to eq 2
      expect(user.identity_ids).to include deleted_user_identity.id
      expect(user.reload.twitter_username).to eq("Twitter")
    end

    it "succeeds after removing a duplicate OAuth identity while preserving MLH links", :aggregate_failures do
      omniauth_mock_providers_payload
      keep_mlh = create(:identity, user: user, provider: "mlh", uid: "keep-mlh-uid")
      delete_mlh = create(:identity, user: user2, provider: "mlh", uid: "dup-mlh-uid")
      create(:identity, user: user, provider: "google_oauth2", uid: "keep-google-uid")
      duplicate_identity = create(:identity, user: user2, provider: "google_oauth2", uid: "dup-google-uid")

      # First attempt reports duplicate Google auth rather than the >=2 auth methods console error
      post merge_admin_user_path(user.id), params: { user: { merge_user_id: user2.id } }
      expect(flash[:danger]).to include("duplicate authentication methods")
      expect(flash[:danger]).to include("(Google)")
      expect(flash[:danger]).not_to include("MLH")

      # Admin removes only the duplicate Google identity (leaving MLH untouched on user2)
      delete remove_identity_admin_user_path(user2.id), params: { user: { identity_id: duplicate_identity.id } }
      expect(flash[:success]).to include("Google")

      sidekiq_assert_enqueued_with(job: Users::DeleteWorker, args: [user2.id, true, "merge"]) do
        post merge_admin_user_path(user.id), params: { user: { merge_user_id: user2.id } }
      end

      expect(flash[:danger]).to be_nil
      expect(keep_mlh.reload.user_id).to eq(user.id)
      expect(Identity.exists?(delete_mlh.id)).to be(false)
    end
  end

  context "when managing activity and roles" do
    it "manages role status transitions and records notes", :aggregate_failures do
      user.add_role(:trusted)
      user.reload

      patch user_status_admin_user_path(user.id), params: {
        user: { user_status: "Comment Suspended", note_for_current_role: "comment suspend this user" }
      }
      expect(user.reload.roles.count).to eq(1)
      expect(user.roles.first.name).to eq("comment_suspended")
      expect(Note.last.content).to eq("comment suspend this user")

      patch user_status_admin_user_path(user.id), params: {
        user: { user_status: "Limited", note_for_current_role: "limited role added" }
      }
      expect(user.reload.roles.pluck(:name)).to include("limited")
      expect(Note.last.content).to eq("limited role added")

      user.add_role(:suspended)
      user.reload

      patch user_status_admin_user_path(user.id), params: {
        user: { user_status: "Super Admin", note_for_current_role: "they deserve it for some reason" }
      }
      expect(user.reload.super_admin?).to be(true)

      put admin_user_path(user.id), params: { user: { new_note: "general note about whatever" } }
      expect(Note.last.content).to eq("general note about whatever")
    end

    it "restricts regular admins from elevated role grants and protected role removals", :aggregate_failures do
      sign_in admin

      patch user_status_admin_user_path(user.id), params: {
        user: { user_status: "Community Leader Level 1", note_for_current_role: "assigning community leader" }
      }
      expect(user.reload.community_leader_level_1?).to be(true)

      patch user_status_admin_user_path(user.id), params: {
        user: { user_status: "Community Leader Level 2", note_for_current_role: "assigning level 2" }
      }
      expect(user.reload.community_leader_level_2?).to be(false)
      expect(request.flash["danger"]).to be_present

      patch user_status_admin_user_path(user.id), params: {
        user: { user_status: "Super Admin", note_for_current_role: "they deserve it for some reason" }
      }
      expect(user.reload.super_admin?).to be(false)
      expect(request.flash["danger"]).to be_present

      role = user.roles.find_by!(name: "community_leader_level_1")
      delete admin_user_path(user.id), params: { user_id: user.id, role_id: role.id }

      expect(user.reload.community_leader_level_1?).to be(false)
      expect(request.flash["success"]).to include("Community Leader Level 1")

      protected_role = user.add_role(:single_resource_admin, OrganizationPageManagement)
      comment_role = user.add_role(:single_resource_admin, Comment)

      expect do
        delete admin_user_path(user.id),
               params: { user_id: user.id, role_id: protected_role.id, resource_type: "OrganizationPageManagement" }
      end.to raise_error(Pundit::NotAuthorizedError)

      delete admin_user_path(user.id),
             params: { user_id: user.id, role_id: comment_role.id, resource_type: "OrganizationPageManagement" }

      expect(user.reload.single_resource_admin_for?(OrganizationPageManagement)).to be true
      expect(user.single_resource_admin_for?(Comment)).to be false
    end

    it "updates profile fields, passwords, and sends password reset emails with notes", :aggregate_failures do
      user.create_profile!(
        summary: "Old summary",
        location: "Old location",
        website_url: "https://old.example.com",
      )

      patch update_profile_admin_user_path(user.id), params: {
        user: { name: "New Name", username: "newuserhandle" },
        profile: { summary: "New summary", location: "New location", website_url: "https://new.example.com" }
      }

      user.reload

      expect(user.name).to eq("New Name")
      expect(user.username).to eq("newuserhandle")
      expect(user.profile.summary).to eq("New summary")
      expect(user.profile.location).to eq("New location")
      expect(user.profile.website_url).to eq("https://new.example.com")
      expect(Note.last.reason).to eq("admin_profile_update")
      expect(Note.last.content).to include("Admin #{super_admin.username} updated profile fields")
      expect(Note.last.content).to include("name:")
      expect(Note.last.content).to include("username:")
      expect(Note.last.content).to include("summary:")
      expect(Note.last.content).to include("location:")
      expect(Note.last.content).to include("website_url:")

      patch update_password_admin_user_path(user.id), params: {
        user: { password: "new-password-123", password_confirmation: "mismatch-456" }
      }

      expect(response).to redirect_to(admin_user_path(user.id, tab: :security))
      expect(flash[:error]).to be_present
      expect(user.reload.valid_password?("new-password-123")).to be(false)

      patch update_password_admin_user_path(user.id), params: {
        user: { password: "new-password-123", password_confirmation: "new-password-123" }
      }

      expect(response).to redirect_to(admin_user_path(user.id, tab: :security))
      expect(user.reload.valid_password?("new-password-123")).to be(true)
      expect(Note.last.reason).to eq("admin_password_update")

      expect do
        perform_enqueued_jobs do
          post send_password_reset_admin_user_path(user.id)
        end
      end.to change(ActionMailer::Base.deliveries, :count).by(1)

      expect(response).to redirect_to(admin_user_path(user.id, tab: :security))
      expect(Note.last.reason).to eq("admin_password_reset")

      email = ActionMailer::Base.deliveries.last
      expect(email.body.encoded).to include(CGI.escapeHTML(super_admin.name))
      expect(email.body.encoded).to include("help you regain access")

      super_admin.update_column(:name, nil)

      expect do
        perform_enqueued_jobs do
          post send_password_reset_admin_user_path(user.id)
        end
      end.to change(ActionMailer::Base.deliveries, :count).by(1)

      expect(ActionMailer::Base.deliveries.last.body.encoded).to include(super_admin.username)
    end

    it "adds tag moderator roles and removes non-admin, resource admin, and tag moderator roles", :aggregate_failures do
      role = user.add_role(:trusted)

      expect do
        delete admin_user_path(user.id), params: { user_id: user.id, role_id: role.id }
      end.to change(user.roles, :count).by(-1)

      expect(user.has_trusted_role?).to be false
      expect(request.flash["success"]).to include("successfully removed from the user!")

      comment_role = user.add_role(:single_resource_admin, Comment)
      user.add_role(:single_resource_admin, Broadcast)

      expect do
        delete admin_user_path(user.id),
               params: { user_id: user.id, role_id: comment_role.id, resource_type: Comment }
      end.to change(user.roles, :count).by(-1)

      expect(user.single_resource_admin_for?(Comment)).to be false
      expect(user.single_resource_admin_for?(Broadcast)).to be true
      expect(request.flash["success"]).to include("successfully removed from the user!")

      tag = create(:tag, name: "ruby")
      post add_tag_mod_role_admin_user_path(user.id), params: { user: { tag_name: tag.name } }
      expect(user.reload.tag_moderator?(tag: tag)).to be true
      expect(response).to redirect_to(admin_user_path(user.id))

      missing_tag_name = "su#{tag.name}per"
      post add_tag_mod_role_admin_user_path(user.id), params: { user: { tag_name: missing_tag_name } }
      expect(flash[:error]).to include("Error: Tag \"#{missing_tag_name}\" was not found")
      expect(response).to redirect_to(admin_user_path(user.id))

      tag2 = create(:tag)
      tag_role = user.roles.find_by!(name: "tag_moderator", resource_type: "Tag", resource_id: tag.id)
      user.add_role(:tag_moderator, tag2)

      expect do
        delete admin_user_path(user.id),
               params: { user_id: user.id, role_id: tag_role.id, resource_type: "Tag", resource_id: tag.id }
      end.to change(user.roles, :count).by(-1)

      user.reload
      expect(user.tag_moderator?(tag: tag)).to be false
      expect(user.tag_moderator?(tag: tag2)).to be true
    end
  end

  context "when deleting user" do
    it "deletes the user's content and purges caches once the background jobs run", :aggregate_failures do
      user.create_profile!
      create(:comment, commentable: article, user: user2)
      offender_comment = create(:comment, commentable: article2, user: user)
      create(:reaction, reactable: article2, user: user)
      user2.follow(user)

      allow(EdgeCache::PurgeByKey).to receive(:call)
      profile_keys = user.profile_cache_keys

      sidekiq_perform_enqueued_jobs(only: Users::DeleteWorker) do
        post full_delete_admin_user_path(user.id)
      end
      sidekiq_perform_enqueued_jobs(only: EdgeCache::PurgeByKeyWorker)

      expect(User.exists?(user.id)).to be(false)
      expect { User.find(user.id) }.to raise_exception(ActiveRecord::RecordNotFound)
      expect(Article.exists?(article.id)).to be(false)
      expect(Comment.where(commentable: article)).to be_empty
      expect(Comment.exists?(offender_comment.id)).to be(false)
      expect(Reaction.where(user_id: user.id)).to be_empty
      expect(Follow.followable_user(user.id)).to be_empty
      expect(Article.exists?(article2.id)).to be(true)
      expect(GDPRDeleteRequest.where(user_id: user.id)).to exist
      expect(EdgeCache::PurgeByKey).to have_received(:call).with(profile_keys, fallback_paths: anything).at_least(:once)
      expect(EdgeCache::PurgeByKey).to have_received(:call)
        .with(array_including(offender_comment.record_key), fallback_paths: anything)
    end

    it "enqueues deletion in the background and enforces admin and activity-threshold authorization",
       :aggregate_failures do
      sign_in admin

      expect do
        post full_delete_admin_user_path(super_admin.id)
      end.to raise_error(Pundit::NotAuthorizedError)

      expect do
        post full_delete_admin_user_path(admin.id)
      end.to raise_error(Pundit::NotAuthorizedError)

      get admin_user_path(user.id)
      expect(response.body).to include(full_delete_admin_user_path(user))

      sidekiq_assert_enqueued_with(job: Users::DeleteWorker, args: [user.id, true]) do
        post full_delete_admin_user_path(user.id)
      end
      expect(User.exists?(user.id)).to be(true)
      expect(response).to redirect_to(admin_users_path)
      expect(request.flash["success"]).to include("is being deleted")
      expect(request.flash["success"]).to include("removed in the background")
      expect(request.flash["success"]).not_to include("fully deleted")

      stub_const("UserPolicy::ADMIN_DELETE_PUBLISHED_ACTIVITY_LIMIT", 1)
      article

      get admin_user_path(user.id)
      expect(response.body).to include(
        I18n.t("views.admin.users.delete.activity_threshold_notice",
               count: UserPolicy::ADMIN_DELETE_PUBLISHED_ACTIVITY_LIMIT),
      )
      expect(response.body).not_to include(full_delete_admin_user_path(user))

      expect do
        post full_delete_admin_user_path(user.id)
      end.to raise_error(Pundit::NotAuthorizedError)

      sign_in super_admin

      get admin_user_path(user.id)
      expect(response.body).to include(
        I18n.t("views.admin.users.delete.activity_threshold_notice",
               count: UserPolicy::ADMIN_DELETE_PUBLISHED_ACTIVITY_LIMIT),
      )
      expect(response.body).to include(full_delete_admin_user_path(user))

      sidekiq_assert_enqueued_jobs(1, only: Users::DeleteWorker) do
        post full_delete_admin_user_path(user.id)
      end

      expect(response).to redirect_to(admin_users_path)
    end
  end

  context "when handling credits" do
    it "adds and removes the proper amount of credits for organizations and users", :aggregate_failures do
      create(:organization_membership, user: super_admin, organization: organization, type_of_user: "admin")

      put admin_user_path(super_admin.id), params: {
        user: { add_org_credits: 10, organization_id: organization.id }
      }
      expect(organization.reload.credits_count).to eq 10
      expect(organization.unspent_credits_count).to eq 10

      put admin_user_path(super_admin.id), params: {
        user: { remove_org_credits: 5, organization_id: organization.id }
      }
      expect(organization.reload.credits_count).to eq 5
      expect(organization.unspent_credits_count).to eq 5

      put admin_user_path(super_admin.id), params: { user: { add_credits: 10 } }
      expect(super_admin.reload.credits_count).to eq 10
      expect(super_admin.unspent_credits_count).to eq 10

      put admin_user_path(super_admin.id), params: { user: { remove_credits: 5 } }
      expect(super_admin.reload.credits_count).to eq 5
      expect(super_admin.unspent_credits_count).to eq 5
    end
  end
  # rubocop:enable RSpec/IndexedLet
end
