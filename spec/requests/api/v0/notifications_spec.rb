require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V0::Notifications" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let_it_be(:notifiables) do
    Array.new(3) { create(:article, user: author, with_tags: false, with_main_image: false) }
  end

  describe "GET /api/notifications/count" do
    before_all do
      create(:notification, user: user, notifiable: notifiables[0], action: "Published", read: false)
      create(:notification, user: user, notifiable: notifiables[1], action: "Published", read: false)
      create(:notification, user: user, notifiable: notifiables[2], action: "Published", read: true)
      create(:notification, user: other_user, notifiable: notifiables[0], action: "Published", read: false)
    end

    it "returns the api-key owner's unread count", :aggregate_failures do
      get "/api/notifications/count", headers: { "api-key" => api_secret.secret }

      expect(controller).to be_a(Api::V0::NotificationsController)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("count" => 2)
    end

    it "returns the signed-in user's unread count" do
      sign_in user

      get "/api/notifications/count"

      expect(response.parsed_body).to eq("count" => 2)
    end

    it "rejects a request without credentials" do
      get "/api/notifications/count"

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a suspended user" do
      user.add_role(:suspended)

      get "/api/notifications/count", headers: { "api-key" => api_secret.secret }

      expect(response).to have_http_status(:unauthorized)
    end

    it "doesn't take a Bearer token" do
      get "/api/notifications/count", headers: { "Authorization" => "Bearer token" }

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
