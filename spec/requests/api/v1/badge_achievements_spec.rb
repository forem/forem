require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/api/badge_achievements" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: admin) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:recipient, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:second_recipient, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:single_award_badge, refind: true) { create(:badge, allow_multiple_awards: false) }
  let_it_be(:challenge_badge, refind: true) { create(:badge, allow_multiple_awards: false, credits_awarded: 0) }

  let(:v1_headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:headers) { v1_headers.merge({ "api-key" => api_secret.secret }) }
  let(:badge_achievement) { create(:badge_achievement, user: user, badge: single_award_badge) }

  def create(name, *traits, **options)
    return super(:user, *([:without_profile] | traits), profile_image: nil, **options) if name == :user

    super
  end

  describe "GET /api/badge_achievements" do
    it "lists achievements and returns the specified achievement", :aggregate_failures do
      badge_achievement
      get api_badge_achievements_path, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to include(badge_achievement.id)

      get api_badge_achievement_path(badge_achievement.id), headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["id"]).to eq(badge_achievement.id)
    end
  end

  describe "POST /api/badge_achievements" do
    let(:award_recipient) { recipient }
    let(:badge_to_award) { challenge_badge }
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

    it "creates achievements with default empty metadata and explicit metadata", :aggregate_failures do
      expect do
        post api_badge_achievements_path, params: valid_params, headers: headers
      end.to change(BadgeAchievement, :count).by(1)

      expect(response).to have_http_status(:created)

      new_achievement = BadgeAchievement.last
      expect(new_achievement.rewarding_context_message_markdown).to eq("Custom award message.")
      expect(new_achievement.include_default_description).to be(false)
      expect(new_achievement.metadata).to eq({})

      params_with_metadata = valid_params.deep_merge(
        badge_achievement: { user_id: user.id, metadata: { "entitlement_id" => "abc-123", "source" => "core" } },
      )

      post api_badge_achievements_path, params: params_with_metadata, headers: headers

      expect(response).to have_http_status(:created)
      expect(BadgeAchievement.last.metadata).to eq("entitlement_id" => "abc-123", "source" => "core")
      expect(response.parsed_body["metadata"]).to eq("entitlement_id" => "abc-123", "source" => "core")
    end

    it "returns 409 on duplicate single-award badges and 422 on other invalid payloads", :aggregate_failures do
      badge_achievement
      duplicate_params = { badge_achievement: { user_id: user.id, badge_id: single_award_badge.id } }

      expect do
        post api_badge_achievements_path, params: duplicate_params, headers: headers
      end.not_to change(BadgeAchievement, :count)

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["errors"]).to be_present
      expect(response.parsed_body["achievement_id"]).to eq(badge_achievement.id)

      invalid_params = { badge_achievement: { user_id: user.id, badge_id: nil } }

      post api_badge_achievements_path, params: invalid_params, headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).not_to have_key("achievement_id")
    end
  end

  describe "DELETE /api/badge_achievements/:id" do
    let!(:achievement_to_delete) { badge_achievement }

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

    it "allows super and BadgeAchievement admins and rejects unrelated admins and regular users",
       :aggregate_failures do
      get api_badge_achievements_path, headers: headers_for(create(:user, :super_admin))
      expect(response).to have_http_status(:ok)

      scoped_admin = create(:user).tap { |u| u.add_role(:single_resource_admin, BadgeAchievement) }
      scoped_headers = headers_for(scoped_admin)
      get api_badge_achievements_path, headers: scoped_headers
      expect(response).to have_http_status(:ok)

      params = { badge_achievement: { user_id: user.id, badge_id: single_award_badge.id } }
      expect do
        post api_badge_achievements_path, params: params, headers: scoped_headers
      end.to change(BadgeAchievement, :count).by(1)
      expect(response).to have_http_status(:created)

      other_admin = create(:user).tap { |u| u.add_role(:single_resource_admin, Badge) }
      get api_badge_achievements_path, headers: headers_for(other_admin)
      expect(response).to have_http_status(:unauthorized)

      get api_badge_achievements_path, headers: headers_for(create(:user))
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "narrow BadgeAchievement sub-permissions (award / revoke)" do
    let(:json_v1_headers) { v1_headers.merge("Content-Type" => "application/json") }
    let(:third_recipient) { user }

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

    it "isolates award-only and revoke-only bots and blocks suspended bots on V0", :aggregate_failures do
      award_bot = grant_bot("award")
      bot_headers = auth_headers_for(award_bot)

      get api_badge_achievements_path, headers: bot_headers
      expect(response).to have_http_status(:unauthorized)

      get api_badge_achievement_path(badge_achievement.id), headers: bot_headers
      expect(response).to have_http_status(:unauthorized)

      delete api_badge_achievement_path(badge_achievement.id), headers: bot_headers
      expect(response).to have_http_status(:unauthorized)
      expect(BadgeAchievement.exists?(badge_achievement.id)).to be(true)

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

      award_bot.add_role(:suspended)
      v0_headers = { "Content-Type" => "application/json",
                     "api-key" => award_bot.api_secrets.first.secret }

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
      let(:target_achievement) { create(:badge_achievement, user: recipient, badge: challenge_badge) }
      let(:super_admin_target_achievement) { create(:badge_achievement, user: user, badge: challenge_badge) }
      let(:matrix_valid_payload) { { id: target_achievement.id } }
      let(:matrix_tier6_super_admin_payload) { { id: super_admin_target_achievement.id } }
      let(:perform_matrix_request) do
        ->(payload:, headers:) { delete api_badge_achievement_path(payload.fetch(:id)), headers: headers }
      end

      it_behaves_like "a 6-tier sub-permission caller matrix"
    end
  end
end
