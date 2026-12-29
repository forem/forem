require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::FollowsController" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:target_users) { create_list(:user, 2, :without_profile, profile_image: nil) }
  let_it_be(:target_orgs) { create_list(:organization, 2) }

  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

  describe "POST /api/follows" do
    it "returns unauthorized if user is not signed in" do
      post "/api/follows", params: { users: [] }, headers: headers
      expect(response).to have_http_status(:unauthorized)
    end

    context "when user is authorized" do
      let(:users_hash) { target_users.map { |target| { id: target.id } } }
      let(:orgs_hash) { target_orgs.map { |org| { id: org.id } } }

      before do
        sign_in user
      end

      it "returns the number of followed users", :aggregate_failures do
        post "/api/follows",
             params: {
               users: users_hash,
               organizations: orgs_hash
             },
             headers: headers

        expected_outcome = users_hash.size + orgs_hash.size
        expect(controller).to be_a(Api::V1::FollowsController)
        expect(response.parsed_body["outcome"]).to include("#{expected_outcome} users")
      end

      it "creates follows" do
        expect do
          sidekiq_perform_enqueued_jobs(only: Users::FollowWorker) do
            post "/api/follows", params: { users: users_hash }, headers: headers
          end
        end.to change(Follow, :count).by(users_hash.size)
      end

      it "can follow users or organizations" do
        expect do
          sidekiq_perform_enqueued_jobs(only: Users::FollowWorker) do
            post "/api/follows",
                 params: {
                   users: [{ id: target_users.first.id }],
                   organizations: [{ id: target_orgs.first.id }]
                 },
                 headers: headers
          end
        end.to change(Follow, :count).by(2)
      end
    end
  end

  describe "GET /api/follows/tags" do
    it "returns unauthorized if user is not signed in" do
      get "/api/follows/tags", headers: headers
      expect(response).to have_http_status(:unauthorized)
    end

    context "when user is authorized" do
      let(:tag1) { create(:tag) }
      let(:tag2) { create(:tag) }
      let(:tag3) { create(:tag) }

      let(:tag1_json) { { id: tag1.id, name: tag1.name, points: 1.0 } }
      let(:tag2_json) { { id: tag2.id, name: tag2.name, points: 1.0 } }

      before do
        sign_in user
        tag3
        [tag1, tag2].each { |tag| user.follow(tag) }
      end

      it "returns only the tags the user follows", :aggregate_failures do
        get "/api/follows/tags", headers: headers
        expect(controller).to be_a(Api::V1::FollowsController)
        body = JSON.parse(response.body, symbolize_names: true)
        expect(body).to contain_exactly(tag1_json, tag2_json)
      end
    end
  end
end
