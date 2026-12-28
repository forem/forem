require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Notifications::Reads" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:following_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:org, refind: true) { create(:organization) }
  let_it_be(:org_admin, refind: true) do
    create(:user, :without_profile, profile_image: nil).tap do |admin|
      create(:organization_membership, user: admin, organization: org, type_of_user: "admin")
    end
  end

  # Helper method to create a follow notification
  def create_follow_notifications(user, following_user)
    follow_instance = following_user.follow(user)
    Notification.send_new_follower_notification_without_delay(follow_instance)
  end

  describe "POST /notifications/reads" do
    context "when using session-based authentication" do
      before { sign_in user }

      it "marks notifications as read" do
        create_follow_notifications(user, following_user)
        expect(user.notifications.unread.count).to eq(1)

        post "/notifications/reads"

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq("read")
        expect(user.notifications.unread.count).to eq(0)
      end

      it "marks both personal and organization notifications as read" do
        # Create notifications for both the organization and the org admin
        create_follow_notifications(org, following_user)
        create_follow_notifications(org_admin, following_user)
        expect(org_admin.notifications.unread.count).to eq(1)
        expect(org.notifications.unread.count).to eq(1)

        # Sign in the organization admin
        sign_in org_admin

        # Send the org_id so that both notifications are marked as read
        post "/notifications/reads", params: { org_id: org.id }

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq("read")
        expect(org_admin.notifications.unread.count).to eq(0)
        expect(org.notifications.unread.count).to eq(0)
      end

      it "scopes the organization update to org-level notifications" do
        create_follow_notifications(org, following_user)
        sign_in org_admin

        queries = []
        callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].start_with?("UPDATE \"notifications\"") }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          post "/notifications/reads", params: { org_id: org.id }
        end

        expect(queries.last).to include("\"notifications\".\"user_id\" IS NULL")
        expect(Notification.for_organization(org.id).unread.count).to eq(0)
      end
    end

    context "when using token-based authentication" do
      let(:token) do
        JWT.encode({ user_id: user.id, exp: 1.hour.from_now.to_i }, Rails.application.secret_key_base, "HS256")
      end

      it "marks notifications as read" do
        create_follow_notifications(user, following_user)
        expect(user.notifications.unread.count).to eq(1)

        post "/notifications/reads", headers: { "Authorization" => "Bearer #{token}" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to eq("read")
        expect(user.notifications.unread.count).to eq(0)
      end

      it "returns an empty response with an invalid token" do
        post "/notifications/reads", headers: { "Authorization" => "Bearer invalid_token" }

        expect(response).to have_http_status(:no_content)
        expect(response.body).to eq("")
      end
    end

    context "when no current user is present" do
      it "returns an empty response" do
        post "/notifications/reads"

        expect(response).to have_http_status(:no_content)
        expect(response.body).to eq("")
      end
    end
  end
end
