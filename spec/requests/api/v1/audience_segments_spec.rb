require "rails_helper"

RSpec.describe "Api::V1::AudienceSegments" do
  let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }

  let(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
  let(:api_secret) { create(:api_secret, user: admin) }
  let(:headers) { v1_headers.merge({ "api-key" => api_secret.secret }) }
  let(:segment_keys) { %w[id type_of review_state name created_at updated_at] }

  def create_users(count)
    create_list(:user, count, :without_profile, profile_image: nil)
  end

  shared_examples "an admin-only protected resource" do
    context "when no API secret is provided" do
      let(:headers) { v1_headers }

      it "returns unauthorized" do
        make_request
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when the authenticated user is not an admin" do
      let(:regular_user) { create(:user, :without_profile, profile_image: nil) }
      let(:regular_api_secret) { create(:api_secret, user: regular_user) }
      let(:headers) { v1_headers.merge({ "api-key" => regular_api_secret.secret }) }

      it "returns unauthorized" do
        make_request
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  shared_examples "an endpoint for only manual audience segments" do
    it "returns not found if the segment is automatic" do
      segment.update!(type_of: "trusted")
      make_request
      expect(response).to have_http_status(:not_found)
    end

    it "returns not found if the segment has been deleted" do
      segment.destroy
      make_request
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /api/segments" do
    subject(:make_request) { get api_segments_path, headers: headers }

    let(:first_manual_segment) { AudienceSegment.create!(type_of: "manual") }
    let(:second_manual_segment) { AudienceSegment.create!(type_of: "manual") }
    let(:automatic_segment) { AudienceSegment.create!(type_of: "trusted") }
    let(:users) { create_users(3) }

    it_behaves_like "an admin-only protected resource"

    it "returns only manual segments including their user counts" do
      first_manual_segment.users << users
      expected_data = [
        hash_including(
          "id" => first_manual_segment.id,
          "type_of" => "manual",
          "user_count" => 3,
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
    end

    it "supports pagination" do
      5.times.each { AudienceSegment.create!(type_of: :manual) }

      get api_segments_path, params: { page: 1, per_page: 3 }, headers: headers
      expect(response.parsed_body.length).to eq(3)
      get api_segments_path, params: { page: 2, per_page: 4 }, headers: headers
      expect(response.parsed_body.length).to eq(1)
    end

    it "respects API_PER_PAGE_MAX env variable limit" do
      5.times.each { AudienceSegment.create!(type_of: :manual) }

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(3)

      get api_segments_path, params: { per_page: 10 }, headers: headers
      expect(response.parsed_body.length).to eq(3)
    end
  end

  describe "GET /api/segments/:id" do
    subject(:make_request) { get api_segment_path(segment.id), headers: headers }

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_users(3) }

    it_behaves_like "an admin-only protected resource"

    it_behaves_like "an endpoint for only manual audience segments"

    it "returns the segment including its user count" do
      segment.users << users

      make_request

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(response.parsed_body).to include(
        "id" => segment.id,
        "type_of" => "manual",
        "user_count" => 3,
      )
    end
  end

  describe "POST /api/segments" do
    subject(:make_request) { post api_segments_path, headers: headers }

    it_behaves_like "an admin-only protected resource"

    it "creates a new manual audience segment" do
      make_request

      expect(response).to have_http_status(:created)
      expect(response.media_type).to eq("application/json")

      segment = AudienceSegment.last
      expect(segment.manual?).to be(true)
      expect(segment).to be_legacy
      expect(segment.name).to be_nil
      expect(response.parsed_body).to include(
        "id" => segment.id,
        "type_of" => "manual",
      )
    end

    context "when creating a draft" do
      subject(:make_request) { post api_segments_path, params: attributes, headers: headers, as: :json }

      let(:attributes) { { review_state: "draft", name: "Release reviewers" } }

      before { FeatureFlag.enable(:audience_segment_drafts) }

      it_behaves_like "an admin-only protected resource"

      it "creates a named manual draft" do
        make_request

        expect(response).to have_http_status(:created)
        expect(response.parsed_body).to include("type_of" => "manual", "review_state" => "draft",
                                                "name" => "Release reviewers")
        expect(response.parsed_body.keys).to match_array(segment_keys)
      end

      it "preserves nameless legacy creation even when drafts are enabled" do
        post api_segments_path, headers: headers

        expect(response).to have_http_status(:created)
        expect(response.parsed_body).to include("review_state" => "legacy", "name" => nil)
      end

      it "does not fall back to a legacy segment when drafts are disabled" do
        FeatureFlag.disable(:audience_segment_drafts)
        expect { make_request }.not_to change(AudienceSegment, :count)
        expect(response).to have_http_status(:not_found)
      end

      it "rejects drafts without a name or attempts to create an approved segment" do
        [{ review_state: "draft" }, { review_state: "approved", name: "Release reviewers" }].each do |params|
          expect { post api_segments_path, params: params, headers: headers, as: :json }
            .not_to change(AudienceSegment, :count)
          expect(response).to have_http_status(:unprocessable_entity)
        end
      end
    end
  end

  describe "PUT /api/segments/:id/approve" do
    subject(:make_request) do
      put approve_api_segment_path(draft), params: { review_token: token }, headers: headers, as: :json
    end

    let(:draft) { create(:audience_segment, review_state: :draft) }
    let(:token) { draft.reload.review_token }
    let(:member) { create(:user, :without_profile, profile_image: nil) }

    before do
      FeatureFlag.enable(:audience_segment_drafts)
      draft.users << member
      Audit::Subscribe.listen :admin_api
    end

    after { Audit::Subscribe.forget :admin_api }

    it_behaves_like "an admin-only protected resource"

    it "approves the roster reviewed with the draft detail token" do
      get api_segment_path(draft), headers: headers
      reviewed_token = response.parsed_body.fetch("review_token")
      expect(reviewed_token).to be_present
      expect(response.parsed_body).to include("user_count" => 1)
      expect(response.parsed_body.keys).to match_array(segment_keys + %w[user_count review_token])

      get users_api_segment_path(draft), headers: headers
      expect(response.parsed_body.pluck("id")).to eq([member.id])

      put approve_api_segment_path(draft), params: { review_token: reviewed_token }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("review_state" => "approved")
      expect(response.parsed_body.keys).to match_array(segment_keys)
      expect(draft.reload).to be_approved
    end

    it "records the approver and segment without the token or roster" do
      make_request

      expect(AuditLog.last).to have_attributes(
        category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY,
        user_id: admin.id,
        slug: "api_audience_segment_approve",
        data: { "action" => "api_audience_segment_approve", "audience_segment_id" => draft.id },
      )
    end

    it "requires a fresh review if the roster changes" do
      get api_segment_path(draft), headers: headers
      reviewed_token = response.parsed_body.fetch("review_token")
      put add_users_api_segment_path(draft), params: { user_ids: [admin.id] }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      put approve_api_segment_path(draft), params: { review_token: reviewed_token }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(draft.reload).to be_draft
      expect(AuditLog.where(slug: "api_audience_segment_approve")).not_to exist
    end

    it "requires a review token" do
      put approve_api_segment_path(draft), headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(draft.reload).to be_draft
    end

    it "does not approve when the flag is turned off" do
      FeatureFlag.disable(:audience_segment_drafts)
      make_request

      expect(response).to have_http_status(:not_found)
      expect(draft.reload).to be_draft
    end

    it "keeps the review token off the list response" do
      get api_segments_path, headers: headers

      expect(response.parsed_body).to include(hash_including("id" => draft.id, "review_state" => "draft"))
      summary = response.parsed_body.detect { |item| item["id"] == draft.id }
      expect(summary).to include("user_count" => 1)
      expect(summary.keys).to match_array(segment_keys + ["user_count"])
    end

    it "does not allow changes to an approved roster, even when the flag is turned off" do
      make_request
      expect(response).to have_http_status(:ok)
      FeatureFlag.disable(:audience_segment_drafts)

      put add_users_api_segment_path(draft), params: { user_ids: [admin.id] }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      put remove_users_api_segment_path(draft), params: { user_ids: [member.id] }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      delete api_segment_path(draft), headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(draft.reload.users).to contain_exactly(member)
    end
  end

  describe "GET /api/segments/:id/users" do
    subject(:make_request) { get users_api_segment_path(segment.id), headers: headers }

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_list(:user, 5, profile_image: nil) }

    it_behaves_like "an admin-only protected resource"

    it_behaves_like "an endpoint for only manual audience segments"

    it "returns a list of users in the segment" do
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
    end

    it "supports pagination" do
      segment.users << users

      get users_api_segment_path(segment.id), params: { page: 1, per_page: 3 }, headers: headers
      expect(response.parsed_body.length).to eq(3)
      get users_api_segment_path(segment.id), params: { page: 2, per_page: 4 }, headers: headers
      expect(response.parsed_body.length).to eq(1)
    end

    it "respects API_PER_PAGE_MAX env variable limit" do
      segment.users << users

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(3)

      get users_api_segment_path(segment.id), params: { per_page: 5 }, headers: headers
      expect(response.parsed_body.length).to eq(3)
    end
  end

  describe "PUT /api/segments/:id/add_users" do
    subject(:make_request) do
      put add_users_api_segment_path(segment.id), params: { user_ids: user_ids }, headers: headers, as: :json
    end

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_users(3) }
    let(:user_ids) { users.map(&:id) }

    it_behaves_like "an admin-only protected resource"

    it_behaves_like "an endpoint for only manual audience segments"

    it "adds the provided users" do
      make_request

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")

      expect(segment.users).to match_array(users)

      data = response.parsed_body
      expect(data["succeeded"]).to match_array(user_ids)
      expect(data["failed"]).to be_empty
    end

    it "returns user ids that failed to be added" do
      fake_user_ids = [999_999, 777_777]
      params = { user_ids: user_ids + fake_user_ids }
      put add_users_api_segment_path(segment.id), params: params, headers: headers, as: :json

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")

      expect(segment.users).to match_array(users)

      data = response.parsed_body
      expect(data["succeeded"]).to match_array(user_ids)
      expect(data["failed"]).to match_array(fake_user_ids)
    end

    it "handles empty, missing or too large user_ids" do
      put add_users_api_segment_path(segment.id), headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      put add_users_api_segment_path(segment.id), params: { user_ids: [] }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)

      params = { user_ids: (1..10_100).to_a }
      put add_users_api_segment_path(segment.id), params: params, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "PUT /api/segments/:id/remove_users" do
    subject(:make_request) do
      put remove_users_api_segment_path(segment.id), params: { user_ids: user_ids }, headers: headers, as: :json
    end

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_users(3) }
    let(:user_ids) { users.map(&:id) }
    let(:retained_users) { create_users(3) }
    let(:users_not_in_segment) { create_users(3) }

    it_behaves_like "an admin-only protected resource"

    it_behaves_like "an endpoint for only manual audience segments"

    it "removes only the provided users if they are part of the segment" do
      segment.users << users << retained_users
      make_request

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")

      expect(segment.users).to match_array(retained_users)

      data = response.parsed_body
      expect(data["succeeded"]).to match_array(user_ids)
      expect(data["failed"]).to be_empty
    end

    it "returns user ids that failed to be removed" do
      segment.users << users << retained_users
      ids_to_fail = [*users_not_in_segment.map(&:id), 123_456]
      params = { user_ids: user_ids + ids_to_fail }
      put remove_users_api_segment_path(segment.id), params: params, headers: headers, as: :json

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")

      expect(segment.users).to match_array(retained_users)

      data = response.parsed_body
      expect(data["succeeded"]).to match_array(user_ids)
      expect(data["failed"]).to match_array(ids_to_fail)
    end

    it "handles empty, missing or too large user_ids" do
      put remove_users_api_segment_path(segment.id), headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      put remove_users_api_segment_path(segment.id), params: { user_ids: [] }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)

      params = { user_ids: (1..10_100).to_a }
      put remove_users_api_segment_path(segment.id), params: params, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "DELETE /api/segments/:id" do
    subject(:make_request) { delete api_segment_path(segment.id), headers: headers }

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) { create_users(3) }
    let(:billboard) { create(:billboard, published: true, approved: true, type_of: "community") }

    it_behaves_like "an admin-only protected resource"

    it_behaves_like "an endpoint for only manual audience segments"

    it "destroys the segment and cleans up its list of users" do
      segment.users << users

      make_request

      expect(response).to have_http_status(:success)
      expect(response.media_type).to eq("application/json")
      expect(AudienceSegment.exists?(segment.id)).to be(false)
      expect(SegmentedUser.where(audience_segment_id: segment.id)).to be_empty
    end

    it "does not destroy the segment or its user list if it is associated with a billboard" do
      segment.users << users
      billboard.update!(audience_segment: segment)

      make_request

      expect(response).to have_http_status(:conflict)
      expect(response.media_type).to eq("application/json")
      expect(response.parsed_body.keys).to include("error")
      expect(segment.reload.users).to match_array(users)
    end

    context "when deleting a draft" do
      let(:segment) { create(:audience_segment, review_state: :draft) }

      it "does not clear the roster as part of deletion" do
        segment.users << users
        make_request

        expect(response).to have_http_status(:conflict)
        expect(response.parsed_body.fetch("error")).to be_present
        expect(segment.reload.users).to match_array(users)
      end

      it "deletes an empty draft" do
        make_request

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.keys).to match_array(segment_keys)
        expect(AudienceSegment.exists?(segment.id)).to be(false)
      end
    end
  end
end
