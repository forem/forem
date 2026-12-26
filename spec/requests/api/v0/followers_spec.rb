require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# Shares Api::FollowersController with V1; pagination, sort order, and blocked-index
# query checks live in spec/requests/api/v1/followers_spec.rb.
RSpec.describe "Api::V0::FollowersController" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let_it_be(:follower, refind: true) { create(:user, :without_profile, name: "Alice <Dev> & Co.") }
  let_it_be(:follow) { follower.follow(user) }
  let(:headers) { { "api-key" => api_secret.secret } }

  describe "GET /api/followers/users" do
    context "when user is unauthorized" do
      it "returns unauthorized" do
        get api_followers_users_path

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when the user is authorized as current_user" do
      it "returns ok" do
        sign_in user

        get api_followers_users_path
        expect(response).to have_http_status(:ok)
      end
    end

    context "when user is authorized with api key" do
      it "returns user's followers list with the correct format", :aggregate_failures do
        get api_followers_users_path, headers: headers
        expect(controller).to be_a(Api::V0::FollowersController)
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

      it "matches Jbuilder byte-for-byte via ForemNative", :aggregate_failures do
        native_results = []
        allow(ForemNative).to receive(:serialize_api_followers_json).and_wrap_original do |method, *args, **kwargs|
          method.call(*args, **kwargs).tap { |res| native_results << res }
        end

        get api_followers_users_path, headers: headers
        native_body = response.body
        expect(native_results.length).to eq(1)
        expect(native_results.first).to be_a(String)

        allow(ForemNative).to receive(:serialize_api_followers_json).and_return(nil)
        get api_followers_users_path, headers: headers
        expect(native_body).to eq(response.body)
      end
    end
  end
end
