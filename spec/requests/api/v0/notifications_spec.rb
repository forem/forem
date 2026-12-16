require "rails_helper"

RSpec.describe "Api::V0::Notifications" do
  let(:user) { create(:user) }

  def create_notification(recipient, read: false)
    create(:notification, user: recipient, notifiable: create(:article), action: "Published", read: read)
  end

  describe "GET /api/notifications/count" do
    before do
      2.times { create_notification(user) }
      create_notification(user, read: true)
      create_notification(create(:user))
    end

    it "returns the api-key owner's unread count" do
      get "/api/notifications/count", headers: { "api-key" => create(:api_secret, user: user).secret }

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

      get "/api/notifications/count", headers: { "api-key" => create(:api_secret, user: user).secret }

      expect(response).to have_http_status(:unauthorized)
    end

    it "doesn't take a Bearer token" do
      get "/api/notifications/count", headers: { "Authorization" => "Bearer token" }

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
