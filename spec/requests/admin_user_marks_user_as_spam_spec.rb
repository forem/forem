require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Spam Toggling for User" do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:non_admin, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:spam_user, refind: true) { create(:user, :spam, :without_profile, profile_image: nil) }

  describe "PUT /users/:id/spam" do
    context "when user exists" do
      before do
        sign_in admin
        put spam_user_path(user)
      end

      it "marks user as spam" do
        expect(response).to have_http_status(:no_content)
        expect(user.reload).to be_spam
      end
    end

    context "when user does not exist" do
      before { sign_in admin }

      it "returns a not found status" do
        put spam_user_path(id: -1)
        expect(response).to have_http_status(:not_found)
      end
    end

    context "when unauthorized" do
      before { sign_in non_admin }

      it "prevents non-admins from marking a user as spam" do
        expect { put spam_user_path(user) }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "DELETE /users/:id/spam" do
    context "when user exists and is marked as spam" do
      before do
        sign_in admin
        delete spam_user_path(spam_user)
      end

      it "removes user from spam" do
        expect(response).to have_http_status(:no_content)
        expect(spam_user.reload).not_to be_spam
      end
    end

    context "when user does not exist" do
      before { sign_in admin }

      it "returns a not found status" do
        delete spam_user_path(id: -1) # Changed to a likely non-existent ID
        expect(response).to have_http_status(:not_found)
      end
    end

    context "when unauthorized" do
      before { sign_in non_admin }

      it "prevents non-admins from removing a user from spam" do
        expect { delete spam_user_path(user) }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when not signed in" do
      it "raises Pundit::NotAuthorizedError instead of NilClassPolicy error" do
        expect { delete spam_user_path(user) }.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  context "with restricted UserModeration mark_spam grant" do
    let(:restricted_mod) { create(:user, :without_profile, profile_image: nil) }

    before do
      restricted_mod.add_role(:single_resource_admin, UserModeration)
      SubPermissions.update_grant(
        user: restricted_mod,
        resource_type: "UserModeration",
        sub_permissions: SubPermissions.build(allow: ["mark_spam"]),
      )
      sign_in restricted_mod
    end

    it "allows PUT /users/:id/spam for ordinary users, refuses admins, and denies DELETE", :aggregate_failures do
      put spam_user_path(user)
      expect(response).to have_http_status(:no_content)
      expect(user.reload).to be_spam

      put spam_user_path(admin)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(admin.reload).not_to be_spam

      expect { delete spam_user_path(spam_user) }.to raise_error(Pundit::NotAuthorizedError)
      expect(spam_user.reload).to be_spam
    end
  end

  context "with unrestricted UserModeration grant" do
    let(:unrestricted_mod) { create(:user, :without_profile, profile_image: nil) }

    before do
      unrestricted_mod.add_role(:single_resource_admin, UserModeration)
      sign_in unrestricted_mod
    end

    it "enforces the spam marking rate limit on PUT /users/:id/spam" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(Settings::RateLimit).to receive(:api_user_spam_marking).and_return(0)

      put spam_user_path(user)
      expect(response).to have_http_status(:too_many_requests)
      expect(user.reload).not_to be_spam
    end
  end
end
