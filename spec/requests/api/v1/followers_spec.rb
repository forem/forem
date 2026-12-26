require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::FollowersController" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let_it_be(:follower, refind: true) { create(:user, :without_profile) }
  let_it_be(:follower2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:follow) { follower.follow(user) }
  let(:headers) { { "api-key" => api_secret.secret, "Accept" => "application/vnd.forem.api-v1+json" } }

  describe "GET /api/followers/users" do
    context "when user is unauthorized" do
      it "returns unauthorized" do
        get api_followers_users_path, headers: { "Accept" => "application/vnd.forem.api-v1+json" }

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when the user is authorized as current_user" do
      it "returns ok" do
        sign_in user

        get api_followers_users_path, headers: { "Accept" => "application/vnd.forem.api-v1+json" }
        expect(response).to have_http_status(:ok)
      end
    end

    context "when user is authorized with api key" do
      it "returns user's followers list with the correct format", :aggregate_failures do
        get api_followers_users_path, headers: headers
        expect(controller).to be_a(Api::V1::FollowersController)
        expect(response).to have_http_status(:ok)

        response_follower = response.parsed_body.first
        expect(response_follower["type_of"]).to eq("user_follower")
        expect(response_follower["id"]).to eq(follow.id)
        expect(response_follower["name"]).to eq(follower.name)
        expect(response_follower["path"]).to eq(follower.path)
        expect(response_follower["username"]).to eq(follower.username)
        expect(response_follower["profile_image"]).to eq(follower.profile_image_url_for(length: 60))
        expect(response_follower["created_at"]).to be_an_instance_of(String)
      end

      it "orders by created_at descending by default, ascending with sort=created_at, and paginates",
         :aggregate_failures do
        # Seed follower2 with a higher PK but earlier created_at so ordering cannot pass vacuously by PK.
        older_follow = follower2.follow(user)
        older_follow.update_column(:created_at, follow.created_at - 1.hour)

        get api_followers_users_path, headers: headers
        expect(response.parsed_body.pluck("id")).to eq([follow.id, older_follow.id])

        get api_followers_users_path, headers: headers, params: { sort: "created_at" }
        expect(response.parsed_body.pluck("id")).to eq([older_follow.id, follow.id])

        get api_followers_users_path, params: { page: 1, per_page: 1 }, headers: headers
        expect(response.parsed_body.pluck("id")).to eq([follow.id])

        get api_followers_users_path, params: { page: 2, per_page: 1 }, headers: headers
        expect(response.parsed_body.pluck("id")).to eq([older_follow.id])

        get api_followers_users_path, params: { page: 3, per_page: 1 }, headers: headers
        expect(response.parsed_body).to eq([])
      end

      it "filters by blocked = false to align with the composite followable_blocked_and_created_at index",
         :aggregate_failures do
        create(:follow, follower: follower2, followable: user, blocked: true)

        follows_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          follows_queries << sql if sql.include?('FROM "follows"') && payload[:name] != "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get api_followers_users_path, headers: headers
        end

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.pluck("user_id")).to eq([follower.id])
        expect(follows_queries.size).to eq(1)
        expect(follows_queries.first).to match(/"follows"\."blocked" = (FALSE|\$\d+)/)
      end
    end
  end
end
