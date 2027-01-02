require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::AudienceSegments" do
  # Group setup precedes the per-example subforem reset. Re-fetch accounts
  # and keys after rollback, keeping grants and memberships example-local.
  let_it_be(:admin, refind: true) do
    RequestStore.clear!
    create(:user, :admin, :without_profile, profile_image: nil)
  end
  let_it_be(:api_secret, refind: true) { create(:api_secret, user: admin) }
  let_it_be(:users, refind: true) { create_users(2) }
  let_it_be(:extra_users, refind: true) { create_users(2) }
  let_it_be(:regular_api_secret, refind: true) { create(:api_secret, user: users.first) }

  let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:headers) { v1_headers.merge({ "api-key" => api_secret.secret }) }
  let(:segment_keys) { %w[id type_of review_state name created_at updated_at] }

  def create_users(count)
    create_list(:user, count, :without_profile, profile_image: nil)
  end

  def call_segment_endpoints(segment_id, request_headers:)
    [
      -> { get api_segment_path(segment_id), headers: request_headers },
      -> { get users_api_segment_path(segment_id), headers: request_headers },
      lambda {
        put approve_api_segment_path(segment_id), params: { review_token: "token" },
                                                  headers: request_headers, as: :json
      },
      -> { put add_users_api_segment_path(segment_id), params: { user_ids: [1] }, headers: request_headers, as: :json },
      lambda {
        put remove_users_api_segment_path(segment_id), params: { user_ids: [1] }, headers: request_headers, as: :json
      },
      -> { delete api_segment_path(segment_id), headers: request_headers },
    ]
  end

  describe "authentication and authorization" do
    it "enforces controller-wide auth filters and rejects unauthenticated and non-admin callers", :aggregate_failures do
      FeatureFlag.enable(:audience_segment_drafts)
      segment = AudienceSegment.create!(type_of: "manual")
      regular_headers = v1_headers.merge("api-key" => regular_api_secret.secret)

      # Controller-wide before_actions guard all actions; HTTP checks cover both unauthorized caller tiers.
      expected_filters = %i[authenticate_with_api_key! require_access]
      auth_callbacks = Api::V1::AudienceSegmentsController._process_action_callbacks
        .select { |cb| cb.kind == :before && expected_filters.include?(cb.filter) }
      expect(auth_callbacks.map(&:filter)).to eq(expected_filters)
      expect(auth_callbacks.flat_map { |cb| cb.instance_variable_get(:@if) + cb.instance_variable_get(:@unless) })
        .to be_empty

      v1_member = call_segment_endpoints(segment.id, request_headers: v1_headers)
      regular_member = call_segment_endpoints(segment.id, request_headers: regular_headers)
      [
        -> { get api_segments_path, headers: v1_headers },
        -> { post api_segments_path, params: { review_state: "draft", name: "Draft" }, headers: v1_headers, as: :json },
        v1_member[2],
        -> { get api_segments_path, headers: regular_headers },
        *regular_member.values_at(3, 5),
      ].each do |req|
        req.call
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  describe "manual segment restriction" do
    it "returns not found for automatic segments across all member endpoints and for deleted segments",
       :aggregate_failures do
      FeatureFlag.enable(:audience_segment_drafts)
      automatic_segment = AudienceSegment.create!(type_of: "trusted")
      deleted_segment = AudienceSegment.create!(type_of: "manual")
      deleted_segment.destroy!

      requests = call_segment_endpoints(automatic_segment.id, request_headers: headers) +
        call_segment_endpoints(deleted_segment.id, request_headers: headers).values_at(0, 3)
      requests.each do |req|
        req.call
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  context "with an API key belonging to a restricted draft helper" do
    let_it_be(:helper, refind: true) do
      RequestStore.clear!
      create(:user, :without_profile, type_of: :member_bot, profile_image: nil).tap do |bot|
        bot.add_role(:single_resource_admin, AudienceSegment)
        SubPermissions.update_grant(user: bot, resource_type: "AudienceSegment",
                                    sub_permissions: SubPermissions.build(allow: %w[manage_own_drafts]))
      end
    end
    let_it_be(:api_secret, refind: true) { create(:api_secret, user: helper) }
    let(:member) { users.first }
    let(:draft) { create(:audience_segment, review_state: :draft, draft_author: helper) }
    let(:metadata_keys) { %w[id name type_of review_state created_at user_count] }

    before do
      FeatureFlag.enable(:audience_segment_drafts)
    end

    it "creates only manual drafts and attributes them to the authenticated actor" do
      allow(Audit::Logger).to receive(:log)
      post api_segments_path, params: { name: "Campaign", type_of: "trusted", draft_author_id: member.id },
                              headers: headers, as: :json

      expect(response).to have_http_status(:created)
      expect(response.parsed_body.keys).to match_array(metadata_keys)
      expect(response.parsed_body.fetch("user_count")).to eq(0)
      segment = AudienceSegment.find(response.parsed_body.fetch("id"))
      expect(segment).to have_attributes(draft_author_id: helper.id, review_state: "draft", type_of: "manual")
      expect(Audit::Logger).to have_received(:log).with(:admin_api, helper,
                                                        { "action" => "api_audience_segment_create",
                                                          "audience_segment_id" => segment.id })
    end

    it "rejects explicit non-draft states and cannot create with drafts disabled" do
      %w[legacy approved].each do |state|
        expect do
          post api_segments_path, params: { review_state: state, name: "Campaign" }, headers: headers, as: :json
        end.not_to change(AudienceSegment, :count)
        expect(response).to have_http_status(:unprocessable_entity)
      end

      FeatureFlag.disable(:audience_segment_drafts)
      expect do
        post api_segments_path, params: { name: "Campaign" }, headers: headers, as: :json
      end.not_to change(AudienceSegment, :count)
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq({ "error" => "forbidden", "status" => 403 })
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
    end

    it "lists and shows only owned draft metadata without querying memberships and denies non-owned segments",
       :aggregate_failures do
      draft.users << member
      other_draft = create(:audience_segment, review_state: :draft, draft_author: admin)
      approved_draft = create(:audience_segment, review_state: :approved, draft_author: helper)
      legacy_segment = create(:audience_segment)
      statements = []
      callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("segmented_users") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get api_segments_path, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.pluck("id")).to eq([draft.id])
        expect(response.parsed_body.first.keys).to match_array(metadata_keys)
        expect(response.parsed_body.first.fetch("user_count")).to eq(1)

        get api_segment_path(draft), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.keys).to match_array(metadata_keys)
        expect(response.parsed_body.fetch("user_count")).to eq(1)
      end
      expect(statements).to be_empty

      # Exhaustive visible_segments/edit_draft? matrix lives in spec/policies/audience_segment_policy_spec.rb.
      [other_draft, approved_draft, legacy_segment].each do |segment|
        put add_users_api_segment_path(segment), params: { user_ids: [member.id] }, headers: headers, as: :json
        expect(response).to have_http_status(:not_found)
        expect(segment.users).to be_empty
      end
      get api_segment_path(other_draft), headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "updates an existing draft without returning or auditing per-user outcomes, even with drafts disabled" do
      FeatureFlag.disable(:audience_segment_drafts)
      allow(Audit::Logger).to receive(:log)
      body = { user_ids: [member.id, -1] }
      statements = []
      callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?("segmented_users") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        put add_users_api_segment_path(draft), params: body, headers: headers, as: :json
        expect(response).to have_http_status(:no_content)
        expect(response.body).to be_empty
        expect(draft.users).to contain_exactly(member)

        put remove_users_api_segment_path(draft), params: body, headers: headers, as: :json
        expect(response).to have_http_status(:no_content)
        expect(response.body).to be_empty
      end
      expect(draft.users.reload).to be_empty
      expect(statements).not_to include(a_string_matching(/COUNT\(|string_agg\(/i))
      %w[add_users remove_users].each do |action|
        expect(Audit::Logger).to have_received(:log).with(:admin_api, helper,
                                                          { "action" => "api_audience_segment_#{action}",
                                                            "audience_segment_id" => draft.id })
      end
    end

    it "returns the same exact total after retrying either membership operation", :aggregate_failures do
      body = { user_ids: [member.id, member.id, helper.id] }
      [[add_users_api_segment_path(draft), 2], [remove_users_api_segment_path(draft), 0]].each do |path, count|
        put path, params: body, headers: headers, as: :json
        expect(response).to have_http_status(:no_content)
        expect(draft.reload.user_count).to eq(count)

        put path, params: body, headers: headers, as: :json
        expect(response).to have_http_status(:no_content)
        get api_segment_path(draft), headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.fetch("user_count")).to eq(count)
      end
    end

    it "rejects malformed and oversized membership requests without echoing submitted identifiers",
       :aggregate_failures do
      expect(Api::V1::AudienceSegmentsController::MAX_USER_IDS).to eq(10_000)
      stub_const("Api::V1::AudienceSegmentsController::MAX_USER_IDS", 3)

      [[member.email], Array.new(4, member.id), [10**30], [-(10**30)]].each do |ids|
        put add_users_api_segment_path(draft), params: { user_ids: ids }, headers: headers, as: :json
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body.fetch("error"))
          .to eq(I18n.t("api.v1.audience_segments_controller.invalid_user_ids"))
      end
      expect(draft.users).to be_empty
    end

    it "skips unregistered accounts when adding members to a draft" do
      unregistered = extra_users.first
      unregistered.update_column(:registered, false)
      put add_users_api_segment_path(draft), params: { user_ids: [member.id, unregistered.id] },
                                             headers: headers, as: :json
      expect(response).to have_http_status(:no_content)
      expect(draft.reload.users).to contain_exactly(member)
    end

    it "isolates two separately authorized bots using their own API keys" do
      second_bot = extra_users.second
      second_bot.update_column(:type_of, User.type_ofs[:member_bot])
      second_bot.add_role(:single_resource_admin, AudienceSegment)
      SubPermissions.update_grant(user: second_bot, resource_type: "AudienceSegment",
                                  sub_permissions: SubPermissions.build(allow: %w[manage_own_drafts]))
      second_headers = v1_headers.merge("api-key" => create(:api_secret, user: second_bot).secret)
      second_draft = create(:audience_segment, review_state: :draft, draft_author: second_bot)

      [[headers, draft, second_draft], [second_headers, second_draft, draft]].each do |key_headers, owned, other|
        get api_segments_path, headers: key_headers
        expect(response.parsed_body.pluck("id")).to eq([owned.id])
        get api_segment_path(other), headers: key_headers
        expect(response).to have_http_status(:not_found)
        put add_users_api_segment_path(other), params: { user_ids: [member.id] }, headers: key_headers, as: :json
        expect(response).to have_http_status(:not_found)
        expect(other.users).to be_empty
      end
    end

    it "cannot read the roster, approve, delete, or target even its own draft", :aggregate_failures do
      draft.users << member
      get users_api_segment_path(draft), headers: headers
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq({ "error" => "forbidden", "status" => 403 })
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
      expect(response.body).not_to include(member.username, member.email)
      put approve_api_segment_path(draft), params: { review_token: draft.review_token }, headers: headers, as: :json
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq({ "error" => "forbidden", "status" => 403 })
      delete api_segment_path(draft), headers: headers
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq({ "error" => "forbidden", "status" => 403 })
      expect(draft.reload).to be_draft
      expect do
        post api_billboards_path, params: { audience_segment_id: draft.id }, headers: headers, as: :json
      end.not_to change(Billboard, :count)
      expect(response).to have_http_status(:unauthorized)
    end

    it "rechecks ownership under the write lock before changing membership" do
      id = draft.id
      owner = admin.id
      change_owner = lambda do |*, payload|
        if payload[:class_name] == "AudienceSegment"
          AudienceSegment.where(id: id, draft_author_id: helper.id).update_all(draft_author_id: owner)
        end
      end
      ActiveSupport::Notifications.subscribed(change_owner, "instantiation.active_record") do
        put add_users_api_segment_path(id), params: { user_ids: [member.id] }, headers: headers, as: :json
      end
      expect(response).to have_http_status(:not_found)
      expect(draft.users).to be_empty
    end

    it "immediately denies the same key once the helper permission is removed" do
      get api_segment_path(draft), headers: headers
      expect(response).to have_http_status(:ok)
      SubPermissions.update_grant(user: helper, resource_type: "AudienceSegment",
                                  sub_permissions: SubPermissions.build(allow: []))

      get api_segment_path(draft), headers: headers
      expect(response).to have_http_status(:unauthorized)
      put add_users_api_segment_path(draft), params: { user_ids: [member.id] }, headers: headers, as: :json
      expect(response).to have_http_status(:unauthorized)
      expect(draft.users).to be_empty
    end
  end

  context "with an API key belonging to an unrestricted AudienceSegment resource admin" do
    let(:segment_admin) do
      extra_users.second.tap { |u| u.add_role(:single_resource_admin, AudienceSegment) }
    end
    let(:api_secret) { create(:api_secret, user: segment_admin) }
    let(:member) { users.first }

    it "manages manual segments without exposing user emails or automatic segments", :aggregate_failures do
      FeatureFlag.enable(:audience_segment_drafts)
      automatic = AudienceSegment.create!(type_of: :trusted)

      post api_segments_path, params: { review_state: "draft", name: "Resource Admin Draft" },
                              headers: headers, as: :json
      expect(response).to have_http_status(:created)
      segment = AudienceSegment.find(response.parsed_body.fetch("id"))

      put add_users_api_segment_path(segment), params: { user_ids: [member.id] }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      get users_api_segment_path(segment), headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([member.id])
      expect(response.body).not_to include(member.email)

      put approve_api_segment_path(segment), params: { review_token: segment.reload.review_token },
                                             headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(segment.reload).to be_approved

      get api_segment_path(automatic), headers: headers
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /api/segments" do
    subject(:make_request) { get api_segments_path, headers: headers }

    let(:first_manual_segment) { AudienceSegment.create!(type_of: "manual") }
    let(:second_manual_segment) { AudienceSegment.create!(type_of: "manual") }
    let(:automatic_segment) { AudienceSegment.create!(type_of: "trusted") }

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
    let(:member) { users.first }

    before do
      FeatureFlag.enable(:audience_segment_drafts)
      draft.users << member
      Audit::Subscribe.listen :admin_api
    end

    after { Audit::Subscribe.forget :admin_api }

    it "approves the reviewed roster, logs the audit entry, hides the token in lists, and locks the roster",
       :aggregate_failures do
      get api_segment_path(draft), headers: headers
      reviewed_token = response.parsed_body.fetch("review_token")
      expect(reviewed_token).to be_present
      expect(response.parsed_body).to include("user_count" => 1)
      expect(response.parsed_body.keys).to match_array(segment_keys + %w[user_count review_token])

      get users_api_segment_path(draft), headers: headers
      expect(response.parsed_body.pluck("id")).to eq([member.id])

      get api_segments_path, headers: headers
      expect(response.parsed_body).to include(hash_including("id" => draft.id, "review_state" => "draft"))
      summary = response.parsed_body.detect { |item| item["id"] == draft.id }
      expect(summary).to include("user_count" => 1)
      expect(summary.keys).to match_array(segment_keys + ["user_count"])

      expect do
        put approve_api_segment_path(draft), params: { review_token: reviewed_token }, headers: headers, as: :json
      end.to change { AuditLog.where(slug: "api_audience_segment_approve").count }.by(1)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("review_state" => "approved")
      expect(response.parsed_body.keys).to match_array(segment_keys)
      expect(draft.reload).to be_approved

      expect(AuditLog.last).to have_attributes(
        category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY,
        user_id: admin.id,
        slug: "api_audience_segment_approve",
        data: { "action" => "api_audience_segment_approve", "audience_segment_id" => draft.id },
      )

      FeatureFlag.disable(:audience_segment_drafts)

      put add_users_api_segment_path(draft), params: { user_ids: [admin.id] }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      put remove_users_api_segment_path(draft), params: { user_ids: [member.id] }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      delete api_segment_path(draft), headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(draft.reload.users).to contain_exactly(member)
    end

    it "rejects approval when the roster changes, the token is missing, or the flag is off", :aggregate_failures do
      get api_segment_path(draft), headers: headers
      reviewed_token = response.parsed_body.fetch("review_token")
      put add_users_api_segment_path(draft), params: { user_ids: [admin.id] }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      put approve_api_segment_path(draft), params: { review_token: reviewed_token }, headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(draft.reload).to be_draft
      expect(AuditLog.where(slug: "api_audience_segment_approve")).not_to exist

      put approve_api_segment_path(draft), headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(draft.reload).to be_draft

      FeatureFlag.disable(:audience_segment_drafts)
      make_request

      expect(response).to have_http_status(:not_found)
      expect(draft.reload).to be_draft
    end
  end

  describe "GET /api/segments/:id/users" do
    subject(:make_request) { get users_api_segment_path(segment.id), headers: headers }

    let(:segment) { AudienceSegment.create!(type_of: "manual") }
    let(:users) do
      [*super(), extra_users.first].each do |u|
        u.create_profile!(summary: "Summary #{u.id}", location: "City #{u.id}", website_url: "https://example.com/#{u.id}")
      end
    end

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
    let(:retained_users) { [extra_users.first] }
    let(:users_not_in_segment) { [extra_users.second] }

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
    let(:billboard) { create(:billboard, published: true, approved: true, organization: nil) }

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
