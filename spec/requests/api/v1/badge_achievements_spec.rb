require "rails_helper"

RSpec.describe "/api/badge_achievements", type: :request do
  let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:admin) { create(:user, :admin) }
  let(:api_secret) { create(:api_secret, user: admin) }
  let(:headers) { v1_headers.merge({ "api-key" => api_secret.secret }) }

  let(:user) { create(:user) }
  let(:single_award_badge) { create(:badge, allow_multiple_awards: false) }
  let!(:badge_achievement) { create(:badge_achievement, user: user, badge: single_award_badge) }

  describe "GET /api/badge_achievements" do
    it "returns a successful response" do
      get api_badge_achievements_path, headers: headers
      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /api/badge_achievements/:id" do
    it "returns the specified achievement" do
      get api_badge_achievement_path(badge_achievement.id), headers: headers
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["id"]).to eq(badge_achievement.id)
    end
  end

  describe "POST /api/badge_achievements" do
    let(:award_recipient) { create(:user) }
    let(:badge_to_award) { create(:badge) }
    let(:valid_params) do
      {
        badge_achievement: {
          user_id: award_recipient.id,
          badge_id: badge_to_award.id,
          rewarding_context_message_markdown: "Custom award message.",
          include_default_description: false
        }
      }
    end

    it "creates a new achievement with valid params and extra context" do
      expect do
        post api_badge_achievements_path, params: valid_params, headers: headers
      end.to change(BadgeAchievement, :count).by(1)

      expect(response).to have_http_status(:created)

      new_achievement = BadgeAchievement.last
      expect(new_achievement.rewarding_context_message_markdown).to eq("Custom award message.")
      expect(new_achievement.include_default_description).to be(false)
    end

    it "creates an achievement with metadata" do
      params_with_metadata = valid_params.deep_merge(
        badge_achievement: { metadata: { "entitlement_id" => "abc-123", "source" => "core" } },
      )

      post api_badge_achievements_path, params: params_with_metadata, headers: headers

      expect(response).to have_http_status(:created)
      expect(BadgeAchievement.last.metadata).to eq("entitlement_id" => "abc-123", "source" => "core")
      expect(response.parsed_body["metadata"]).to eq("entitlement_id" => "abc-123", "source" => "core")
    end

    it "defaults metadata to an empty hash when omitted" do
      post api_badge_achievements_path, params: valid_params, headers: headers

      expect(response).to have_http_status(:created)
      expect(BadgeAchievement.last.metadata).to eq({})
    end

    context "when the user already holds a single-award badge" do
      let(:duplicate_params) do
        { badge_achievement: { user_id: user.id, badge_id: single_award_badge.id } }
      end

      it "does not create a duplicate achievement" do
        expect do
          post api_badge_achievements_path, params: duplicate_params, headers: headers
        end.not_to change(BadgeAchievement, :count)
      end

      it "returns 409 with the id of the achievement that blocked it" do
        post api_badge_achievements_path, params: duplicate_params, headers: headers

        expect(response).to have_http_status(:conflict)
        expect(response.parsed_body["errors"]).to be_present
        expect(response.parsed_body["achievement_id"]).to eq(badge_achievement.id)
      end
    end

    it "returns 422 for a payload that is invalid for other reasons" do
      invalid_params = { badge_achievement: { user_id: user.id, badge_id: nil } }

      post api_badge_achievements_path, params: invalid_params, headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).not_to have_key("achievement_id")
    end
  end

  describe "DELETE /api/badge_achievements/:id" do
    let!(:achievement_to_delete) { create(:badge_achievement) }

    it "deletes the achievement" do
      expect do
        delete api_badge_achievement_path(achievement_to_delete.id), headers: headers
      end.to change(BadgeAchievement, :count).by(-1)

      expect(response).to have_http_status(:no_content)
    end
  end

  describe "access control" do
    def headers_for(api_user)
      v1_headers.merge({ "api-key" => create(:api_secret, user: api_user).secret })
    end

    it "allows super admins" do
      get api_badge_achievements_path, headers: headers_for(create(:user, :super_admin))
      expect(response).to have_http_status(:ok)
    end

    it "allows single resource admins for BadgeAchievement" do
      scoped_admin = create(:user).tap { |u| u.add_role(:single_resource_admin, BadgeAchievement) }
      get api_badge_achievements_path, headers: headers_for(scoped_admin)
      expect(response).to have_http_status(:ok)
    end

    it "lets single resource admins for BadgeAchievement award badges" do
      scoped_admin = create(:user).tap { |u| u.add_role(:single_resource_admin, BadgeAchievement) }
      params = { badge_achievement: { user_id: create(:user).id, badge_id: create(:badge).id } }

      expect do
        post api_badge_achievements_path, params: params, headers: headers_for(scoped_admin)
      end.to change(BadgeAchievement, :count).by(1)
      expect(response).to have_http_status(:created)
    end

    it "rejects single resource admins for an unrelated resource" do
      other_admin = create(:user).tap { |u| u.add_role(:single_resource_admin, Badge) }
      get api_badge_achievements_path, headers: headers_for(other_admin)
      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects regular users" do
      get api_badge_achievements_path, headers: headers_for(create(:user))
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "narrow BadgeAchievement sub-permissions (award / revoke)" do
    let(:json_v1_headers) { v1_headers.merge("Content-Type" => "application/json") }
    let(:recipient) { create(:user) }
    let(:second_recipient) { create(:user) }
    let(:third_recipient) { create(:user) }
    let(:challenge_badge) { create(:badge, allow_multiple_awards: false, credits_awarded: 0) }

    before { Audit::Subscribe.listen(:admin_api) }
    after { Audit::Subscribe.forget(:admin_api) }

    def grant_bot(*clauses)
      create(:user).tap do |u|
        u.add_role(:single_resource_admin, BadgeAchievement)
        SubPermissions.update_grant(
          user: u,
          resource_type: "BadgeAchievement",
          sub_permissions: SubPermissions.build(allow: clauses),
        )
      end
    end

    def auth_headers_for(actor)
      json_v1_headers.merge("api-key" => create(:api_secret, user: actor).secret)
    end

    it "isolates award-only bots from GET index, GET show, and DELETE revoke", :aggregate_failures do
      award_bot = grant_bot("award")
      bot_headers = auth_headers_for(award_bot)

      get api_badge_achievements_path, headers: bot_headers
      expect(response).to have_http_status(:unauthorized)

      get api_badge_achievement_path(badge_achievement.id), headers: bot_headers
      expect(response).to have_http_status(:unauthorized)

      delete api_badge_achievement_path(badge_achievement.id), headers: bot_headers
      expect(response).to have_http_status(:unauthorized)
      expect(BadgeAchievement.exists?(badge_achievement.id)).to be(true)
    end

    it "isolates revoke-only bots from GET index, GET show, and POST award", :aggregate_failures do
      revoke_bot = grant_bot("revoke")
      bot_headers = auth_headers_for(revoke_bot)

      get api_badge_achievements_path, headers: bot_headers
      expect(response).to have_http_status(:unauthorized)

      get api_badge_achievement_path(badge_achievement.id), headers: bot_headers
      expect(response).to have_http_status(:unauthorized)

      post api_badge_achievements_path,
           params: { badge_achievement: { user_id: recipient.id, badge_id: challenge_badge.id } }.to_json,
           headers: bot_headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "blocks suspended bots on V0 as well as V1", :aggregate_failures do
      suspended_bot = grant_bot("award")
      suspended_bot.add_role(:suspended)
      v0_headers = { "Content-Type" => "application/json",
                     "api-key" => create(:api_secret, user: suspended_bot).secret }

      post api_badge_achievements_path,
           params: { badge_achievement: { user_id: recipient.id, badge_id: challenge_badge.id } }.to_json,
           headers: v0_headers
      expect(response).to have_http_status(:unauthorized)
    end

    context "with the 6-tier sub-permission caller matrix for award" do
      let(:matrix_resource_class) { BadgeAchievement }
      let(:matrix_clause) { "award" }
      let(:matrix_headers) { json_v1_headers }
      let(:matrix_success_status) { :created }
      let(:matrix_replay_status) { :conflict }
      let(:matrix_replay_compare_body) { false }
      let(:matrix_audit_slug) { "api_badge_achievement_create" }
      let(:matrix_rate_limit_setting) { :api_badge_achievement_creation }
      let(:matrix_valid_payload) do
        { badge_achievement: { user_id: recipient.id, badge_id: challenge_badge.id } }
      end
      let(:matrix_second_valid_payload) do
        { badge_achievement: { user_id: second_recipient.id, badge_id: challenge_badge.id } }
      end
      let(:matrix_tier6_super_admin_payload) do
        { badge_achievement: { user_id: third_recipient.id, badge_id: challenge_badge.id } }
      end
      let(:perform_matrix_request) do
        ->(payload:, headers:) { post api_badge_achievements_path, params: payload.to_json, headers: headers }
      end

      it_behaves_like "a 6-tier sub-permission caller matrix"
    end

    context "with the 6-tier sub-permission caller matrix for revoke" do
      let(:matrix_resource_class) { BadgeAchievement }
      let(:matrix_clause) { "revoke" }
      let(:matrix_headers) { json_v1_headers }
      let(:matrix_success_status) { :no_content }
      let(:matrix_replay_status) { nil }
      let(:matrix_audit_slug) { "api_badge_achievement_destroy" }
      let!(:target_achievement) { create(:badge_achievement) }
      let!(:super_admin_target_achievement) { create(:badge_achievement) }
      let(:matrix_valid_payload) { { id: target_achievement.id } }
      let(:matrix_tier6_super_admin_payload) { { id: super_admin_target_achievement.id } }
      let(:perform_matrix_request) do
        ->(payload:, headers:) { delete api_badge_achievement_path(payload.fetch(:id)), headers: headers }
      end

      it_behaves_like "a 6-tier sub-permission caller matrix"
    end
  end
end
