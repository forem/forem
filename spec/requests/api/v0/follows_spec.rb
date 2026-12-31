require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# Shares Api::FollowsController with V1; organization/multi-user follow creation and
# unfollowed-tag exclusion checks live in spec/requests/api/v1/follows_spec.rb.
RSpec.describe "Api::V0::FollowsController" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:target_user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  describe "POST /api/follows" do
    it "returns unauthorized if user is not signed in" do
      post "/api/follows", params: { users: [] }
      expect(response).to have_http_status(:unauthorized)
    end

    context "when user is authorized" do
      let(:users_hash) { [{ id: target_user.id }] }

      before do
        sign_in user
      end

      it "creates follows and returns the followed count", :aggregate_failures do
        expect do
          sidekiq_perform_enqueued_jobs(only: Users::FollowWorker) do
            post "/api/follows", params: { users: users_hash }
          end
        end.to change(Follow, :count).by(users_hash.size)
        expect(controller).to be_a(Api::V0::FollowsController)
        expect(response.parsed_body["outcome"]).to eq("followed 1 user")
        expect(user.following?(target_user)).to be(true)
      end
    end
  end

  describe "GET /api/follows/tags" do
    it "returns unauthorized if user is not signed in" do
      get "/api/follows/tags"
      expect(response).to have_http_status(:unauthorized)
    end

    context "when user is authorized" do
      let(:tag1) { create(:tag) }
      let(:tag2) { create(:tag) }

      let(:tag1_json) { { id: tag1.id, name: tag1.name, points: 1.0 } }
      let(:tag2_json) { { id: tag2.id, name: tag2.name, points: 1.0 } }

      before do
        sign_in user
        [tag1, tag2].each { |tag| user.follow(tag) }
      end

      it "returns followed tags and matches Jbuilder byte-for-byte via ForemNative", :aggregate_failures do
        native_results = []
        allow(ForemNative).to receive(:serialize_api_followed_tags_json).and_wrap_original do |method, *args, **kwargs|
          method.call(*args, **kwargs).tap { |res| native_results << res }
        end

        get "/api/follows/tags"
        expect(controller).to be_a(Api::V0::FollowsController)
        native_body = response.body
        expect(native_results.length).to eq(1)
        expect(native_results.first).to be_a(String)
        expect(JSON.parse(native_body, symbolize_names: true)).to contain_exactly(tag1_json, tag2_json)

        allow(ForemNative).to receive(:serialize_api_followed_tags_json).and_return(nil)
        get "/api/follows/tags"
        expect(native_body).to eq(response.body)
      end
    end
  end
end
