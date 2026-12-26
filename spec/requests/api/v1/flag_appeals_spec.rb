require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::FlagAppeals" do
  before_all { RequestStore.clear! }

  let(:v1_headers) do
    {
      "Content-Type" => "application/json",
      "Accept" => "application/vnd.forem.api-v1+json"
    }
  end

  let_it_be(:mascot, refind: true) { create(:user) }
  let_it_be(:reject_bot, refind: true) { grant_bot(%w[reject]) }
  let_it_be(:reject_bot_secret) { create(:api_secret, user: reject_bot) }

  before do
    allow(Settings::General).to receive(:mascot_user_id) { mascot.id }
    Audit::Subscribe.listen(:admin_api)
  end

  after { Audit::Subscribe.forget(:admin_api) }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user
    return super(:article, *traits, with_tags: false, with_main_image: false, **options) if name == :article

    super
  end

  def grant_bot(clauses)
    create(:user).tap do |u|
      u.add_role(:single_resource_admin, FlagAppeal)
      SubPermissions.update_grant(
        user: u,
        resource_type: "FlagAppeal",
        sub_permissions: SubPermissions.build(allow: clauses),
      )
    end
  end

  def create_auto_flagged_appeal
    flagged_user = create(:user, :spam)
    AuditLog.create!(
      user_id: mascot.id,
      category: Appeals::Resolver::AUTOMATIC_BLOCK_CATEGORY,
      slug: "automatic_spam",
      data: { "target_user_id" => flagged_user.id },
    )
    create(:flag_appeal, user: flagged_user, appealable: flagged_user)
  end

  describe "PATCH /api/flag_appeals/:id (reject clause)" do
    let_it_be(:ordinary_user, refind: true) { create(:user, :spam) }
    let_it_be(:appeal, refind: true) { create(:flag_appeal, user: ordinary_user, appealable: ordinary_user) }
    let(:headers) { v1_headers.merge("api-key" => reject_bot_secret.secret) }

    context "with the 6-tier sub-permission caller matrix" do
      let_it_be(:second_user, refind: true) { create(:user, :spam) }
      let_it_be(:second_appeal, refind: true) { create(:flag_appeal, user: second_user, appealable: second_user) }
      let(:matrix_resource_class) { FlagAppeal }
      let(:matrix_clause) { "reject" }
      let(:matrix_headers) { v1_headers }
      let(:matrix_success_status) { :ok }
      let(:matrix_replay_status) { :ok }
      let(:matrix_audit_slug) { "api_flag_appeal_reject" }
      let(:matrix_rate_limit_setting) { :api_flag_appeal_resolution }
      let(:matrix_valid_payload) { { id: appeal.id, body: { resolution: "reject" } } }
      let(:matrix_second_valid_payload) { { id: second_appeal.id, body: { resolution: "reject" } } }
      let(:perform_matrix_request) do
        lambda do |payload:, headers:|
          patch api_flag_appeal_path(payload.fetch(:id)),
                params: payload.fetch(:body).to_json,
                headers: headers
        end
      end

      it_behaves_like "a 6-tier sub-permission caller matrix"
    end

    it "blocks a reject-only bot from approving appeals and returns minimal JSON on reject",
       :aggregate_failures do
      patch api_flag_appeal_path(appeal), params: { resolution: "approve" }.to_json, headers: headers
      expect(response).to have_http_status(:unauthorized)
      expect(appeal.reload.open?).to be(true)

      patch api_flag_appeal_path(appeal), params: { resolution: "reject" }.to_json, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body).to eq(
        "id" => appeal.id,
        "status" => "rejected",
        "appealable_type" => "User",
      )
      expect(appeal.reload.rejected?).to be(true)
    end

    it "returns 404 when the appeal does not exist and 409 when already resolved in opposite status",
       :aggregate_failures do
      patch api_flag_appeal_path(999_999_999), params: { resolution: "reject" }.to_json, headers: headers
      expect(response).to have_http_status(:not_found)

      patch api_flag_appeal_path("99999999999999999999999999999"), params: { resolution: "reject" }.to_json,
                                                                   headers: headers
      expect(response).to have_http_status(:not_found)

      appeal.update!(status: :approved)
      patch api_flag_appeal_path(appeal), params: { resolution: "reject" }.to_json, headers: headers
      expect(response).to have_http_status(:conflict)
      expect(appeal.reload.approved?).to be(true)
    end
  end

  describe "PATCH /api/flag_appeals/:id (approve clause & human-ban floor)" do
    let_it_be(:auto_appeal, refind: true) { create_auto_flagged_appeal }

    context "with the 6-tier sub-permission caller matrix" do
      let_it_be(:second_auto_appeal, refind: true) { create_auto_flagged_appeal }
      let(:matrix_resource_class) { FlagAppeal }
      let(:matrix_clause) { "approve" }
      let(:matrix_headers) { v1_headers }
      let(:matrix_success_status) { :ok }
      let(:matrix_replay_status) { :ok }
      let(:matrix_audit_slug) { "api_flag_appeal_approve" }
      let(:matrix_rate_limit_setting) { :api_flag_appeal_resolution }
      let(:matrix_valid_payload) { { id: auto_appeal.id, body: { resolution: "approve" } } }
      let(:matrix_second_valid_payload) { { id: second_auto_appeal.id, body: { resolution: "approve" } } }
      let(:perform_matrix_request) do
        lambda do |payload:, headers:|
          patch api_flag_appeal_path(payload.fetch(:id)),
                params: payload.fetch(:body).to_json,
                headers: headers
        end
      end

      it_behaves_like "a 6-tier sub-permission caller matrix"
    end

    # Full human-ban / moderator-flag floor matrix is covered in spec/services/flag_appeals/resolve_spec.rb.
    it "enforces restricted human-ban and self-appeal HTTP floors while allowing unrestricted admin approval",
       :aggregate_failures do
      bot = grant_bot(%w[approve reject])
      headers = v1_headers.merge("api-key" => create(:api_secret, user: bot).secret)
      human_banned = create(:user, :suspended)
      human_ban_appeal = create(:flag_appeal, user: human_banned, appealable: human_banned)
      own_flagged_article = create(:article, user: bot, automod_label: "clear_and_obvious_spam")
      self_appeal = create(:flag_appeal, user: bot, appealable: own_flagged_article)

      [human_ban_appeal, self_appeal].each do |blocked_appeal|
        patch api_flag_appeal_path(blocked_appeal), params: { resolution: "approve" }.to_json, headers: headers
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(blocked_appeal.reload.open?).to be(true)
      end

      patch api_flag_appeal_path(self_appeal), params: { resolution: "reject" }.to_json, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(self_appeal.reload.open?).to be(true)

      approve_only_bot = grant_bot(%w[approve])
      approve_only_headers = v1_headers.merge("api-key" => create(:api_secret, user: approve_only_bot).secret)
      patch api_flag_appeal_path(auto_appeal), params: { resolution: "reject" }.to_json, headers: approve_only_headers
      expect(response).to have_http_status(:unauthorized)

      admin = create(:user, :admin)
      admin_headers = v1_headers.merge("api-key" => create(:api_secret, user: admin).secret)
      patch api_flag_appeal_path(human_ban_appeal), params: { resolution: "approve" }.to_json, headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(human_ban_appeal.reload.approved?).to be(true)
    end
  end
end
