require "rails_helper"

RSpec.describe "Api::V1::AudienceSegments" do
  let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }

  let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
  let(:api_secret) { create(:api_secret, user: admin) }
  let(:headers) { v1_headers.merge({ "api-key" => api_secret.secret }) }

  def create_users(count)
    create_list(:user, count, :without_profile, profile_image: nil)
  end

  def call_segment_endpoints(segment_id, request_headers:)
    [
      -> { get api_segment_path(segment_id), headers: request_headers },
      -> { get users_api_segment_path(segment_id), headers: request_headers },
      -> { put add_users_api_segment_path(segment_id), params: { user_ids: [1] }, headers: request_headers, as: :json },
      lambda {
        put remove_users_api_segment_path(segment_id), params: { user_ids: [1] }, headers: request_headers, as: :json
      },
      -> { delete api_segment_path(segment_id), headers: request_headers },
    ]
  end

  describe "authentication and authorization" do
    it "returns unauthorized when no API secret is provided or user is not an admin", :aggregate_failures do
      segment = AudienceSegment.create!(type_of: "manual")
      regular_user = create(:user, :without_profile, profile_image: nil)
      regular_api_secret = create(:api_secret, user: regular_user)
      regular_headers = v1_headers.merge("api-key" => regular_api_secret.secret)

      [v1_headers, regular_headers].each do |request_headers|
        [
          -> { get api_segments_path, headers: request_headers },
          -> { post api_segments_path, headers: request_headers },
          *call_segment_endpoints(segment.id, request_headers: request_headers),
        ].each do |req|
          req.call
          expect(response).to have_http_status(:unauthorized)
        end
      end
    end
  end

  describe "manual segment restriction" do
    it "returns not found for automatic and deleted segments across all member endpoints", :aggregate_failures do
      automatic_segment = AudienceSegment.create!(type_of: "trusted")
      deleted_segment = AudienceSegment.create!(type_of: "manual")
      deleted_segment.destroy!

      [automatic_segment.id, deleted_segment.id].each do |segment_id|
        call_segment_endpoints(segment_id, request_headers: headers).each do |req|
          req.call
          expect(response).to have_http_status(:not_found)
        end
      end
    end
  end

  describe "GET /api/segments" do
    subject(:make_request) { get api_segments_path, headers: headers }

    let(:first_manual_segment) { AudienceSegment.create!(type_of: "manual") }
    let(:second_manual_segment) { AudienceSegment.create!(type_of: "manual") }
    let(:automatic_segment) { AudienceSegment.create!(type_of: "trusted") }
    let(:users) { create_users(2) }

    it "returns only manual segments with user counts, supports pagination, and respects API_PER_PAGE_MAX",
       :aggregate_failures do
      first_manual_segment.users << users
      2.times { AudienceSegment.create!(type_of: :manual) }
      expected_data = [
        hash_including(
          "id" => first_manual_segment.id,
          "type_of" => "manual",
          "user_count" => 2,
        ),
        hash_including(
          "id" => second_manual_segment.id,
          "type_of" => "manual",
          "user_count" => 0,
        ),
      ]
      excluded_data = hash_including("id" => automatic_segment.id)

      make_request

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")

      expect(response.parsed_body).to include(*expected_data)
      expect(response.parsed_body).not_to include(excluded_data)

      get api_segments_path, params: { page: 1, per_page: 2 }, headers: headers
      expect(response.parsed_body.length).to eq(2)
      get api_segments_path, params: { page: 2, per_page: 3 }, headers: headers
      expect(response.parsed_body.length).to eq(1)

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)

      get api_segments_path, params: { per_page: 10 }, headers: headers
      expect(response.parsed_body.length).to eq(2)
    end
  end

  describe "GET /api/segments/:id" do
    subject(:make_request) { get api_segment_path(segment.id), headers: headers }

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_users(2) }

    it "returns the segment including its user count", :aggregate_failures do
      segment.users << users

      make_request

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(response.parsed_body).to include(
        "id" => segment.id,
        "type_of" => "manual",
        "user_count" => 2,
      )
    end
  end

  describe "POST /api/segments" do
    subject(:make_request) { post api_segments_path, headers: headers }

    it "creates a new manual audience segment", :aggregate_failures do
      make_request

      expect(response).to have_http_status(:created)
      expect(response.media_type).to eq("application/json")

      segment = AudienceSegment.last
      expect(segment.manual?).to be(true)
      expect(response.parsed_body).to include(
        "id" => segment.id,
        "type_of" => "manual",
      )
    end
  end

  describe "GET /api/segments/:id/users" do
    subject(:make_request) { get users_api_segment_path(segment.id), headers: headers }

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_list(:user, 3, profile_image: nil) }

    it "returns users in the segment, supports pagination, and respects API_PER_PAGE_MAX", :aggregate_failures do
      segment.users << users

      expected_data = users.map do |user|
        hash_including(
          "id" => user.id,
          "username" => user.username,
          "name" => user.name,
          "twitter_username" => user.twitter_username,
          "github_username" => user.github_username,
          "summary" => user.profile.summary,
          "location" => user.profile.location,
          "website_url" => user.profile.website_url,
        )
      end

      make_request

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(response.parsed_body).to match_array(expected_data)

      get users_api_segment_path(segment.id), params: { page: 1, per_page: 2 }, headers: headers
      expect(response.parsed_body.length).to eq(2)
      get users_api_segment_path(segment.id), params: { page: 2, per_page: 2 }, headers: headers
      expect(response.parsed_body.length).to eq(1)

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)

      get users_api_segment_path(segment.id), params: { per_page: 5 }, headers: headers
      expect(response.parsed_body.length).to eq(2)
    end
  end

  describe "PUT /api/segments/:id/add_users" do
    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_users(2) }

    it "adds users, reports failed ids, and rejects empty, missing, or too large user_ids", :aggregate_failures do
      put add_users_api_segment_path(segment.id), params: { user_ids: [users.first.id] }, headers: headers, as: :json

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(segment.users).to contain_exactly(users.first)

      data = response.parsed_body
      expect(data["succeeded"]).to contain_exactly(users.first.id)
      expect(data["failed"]).to be_empty

      fake_user_ids = [999_999, 777_777]
      params = { user_ids: [users.second.id, *fake_user_ids] }
      put add_users_api_segment_path(segment.id), params: params, headers: headers, as: :json

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(segment.reload.users).to match_array(users)

      data = response.parsed_body
      expect(data["succeeded"]).to contain_exactly(users.second.id)
      expect(data["failed"]).to match_array(fake_user_ids)

      stub_const("Api::V1::AudienceSegmentsController::MAX_USER_IDS", 3)

      put add_users_api_segment_path(segment.id), headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      put add_users_api_segment_path(segment.id), params: { user_ids: [] }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)

      params = { user_ids: (1..4).to_a }
      put add_users_api_segment_path(segment.id), params: params, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "PUT /api/segments/:id/remove_users" do
    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_users(2) }
    let(:retained_users) { create_users(1) }
    let(:users_not_in_segment) { create_users(1) }

    it "removes member users, reports failed ids, and rejects empty, missing, or too large user_ids",
       :aggregate_failures do
      segment.users << users << retained_users
      put remove_users_api_segment_path(segment.id), params: { user_ids: [users.first.id] }, headers: headers, as: :json

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(segment.reload.users).to contain_exactly(users.second, *retained_users)

      data = response.parsed_body
      expect(data["succeeded"]).to contain_exactly(users.first.id)
      expect(data["failed"]).to be_empty

      ids_to_fail = [*users_not_in_segment.map(&:id), 123_456]
      params = { user_ids: [users.second.id, *ids_to_fail] }
      put remove_users_api_segment_path(segment.id), params: params, headers: headers, as: :json

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(segment.reload.users).to match_array(retained_users)

      data = response.parsed_body
      expect(data["succeeded"]).to contain_exactly(users.second.id)
      expect(data["failed"]).to match_array(ids_to_fail)

      stub_const("Api::V1::AudienceSegmentsController::MAX_USER_IDS", 3)

      put remove_users_api_segment_path(segment.id), headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      put remove_users_api_segment_path(segment.id), params: { user_ids: [] }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)

      params = { user_ids: (1..4).to_a }
      put remove_users_api_segment_path(segment.id), params: params, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "DELETE /api/segments/:id" do
    subject(:make_request) { delete api_segment_path(segment.id), headers: headers }

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_users(2) }
    let(:billboard) { create(:billboard, published: true, approved: true, type_of: "community") }

    it "blocks deletion while attached to a billboard and destroys the segment once detached", :aggregate_failures do
      segment.users << users
      billboard.update!(audience_segment: segment)

      make_request

      expect(response).to have_http_status(:conflict)
      expect(response.media_type).to eq("application/json")
      expect(response.parsed_body.keys).to include("error")
      expect(segment.reload.users).to match_array(users)

      billboard.destroy!
      delete api_segment_path(segment.id), headers: headers

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(AudienceSegment.exists?(segment.id)).to be(false)
      expect(SegmentedUser.where(audience_segment_id: segment.id)).to be_empty
    end
  end
end
