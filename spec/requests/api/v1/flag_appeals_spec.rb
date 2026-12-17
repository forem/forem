require "rails_helper"

RSpec.describe "Api::V1::FlagAppeals" do
  let(:v1_headers) do
    {
      "Content-Type" => "application/json",
      "Accept" => "application/vnd.forem.api-v1+json"
    }
  end
  let(:mascot) { create(:user) }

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
    let(:ordinary_user) { create(:user, :spam) }
    let!(:appeal) { create(:flag_appeal, user: ordinary_user, appealable: ordinary_user) }

    context "with the 6-tier sub-permission caller matrix" do
      let(:second_user) { create(:user, :spam) }
      let(:second_appeal) { create(:flag_appeal, user: second_user, appealable: second_user) }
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
      bot = grant_bot(%w[reject])
      headers = v1_headers.merge("api-key" => create(:api_secret, user: bot).secret)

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
      bot = grant_bot(%w[reject])
      headers = v1_headers.merge("api-key" => create(:api_secret, user: bot).secret)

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
    let!(:auto_appeal) { create_auto_flagged_appeal }

    context "with the 6-tier sub-permission caller matrix" do
      let(:second_auto_appeal) { create_auto_flagged_appeal }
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

    it "refuses restricted approval of human-banned, Spammer-noted, human-vomited, spam-marked, and self appeals",
       :aggregate_failures do
      bot = grant_bot(%w[approve reject])
      headers = v1_headers.merge("api-key" => create(:api_secret, user: bot).secret)

      human_banned = create(:user, :suspended)
      human_ban_appeal = create(:flag_appeal, user: human_banned, appealable: human_banned)

      spammer_noted_appeal = create_auto_flagged_appeal
      Note.create!(author_id: create(:user, :admin).id, noteable: spammer_noted_appeal.user,
                   reason: "Spammer", content: "Confirmed spammer")

      human_vomit_appeal = create_auto_flagged_appeal
      create(:reaction, category: "vomit", reactable: human_vomit_appeal.user, user: create(:user, :trusted))

      confirmed_article_vomit_appeal = create_auto_flagged_appeal
      other_article = create(:article, user: confirmed_article_vomit_appeal.user)
      create(:reaction, category: "vomit", status: "confirmed", reactable: other_article, user: mascot)

      human_article_vomit_appeal = create_auto_flagged_appeal
      human_flagged_article = create(:article, user: human_article_vomit_appeal.user)
      create(:reaction, category: "vomit", status: "valid", reactable: human_flagged_article,
                        user: create(:user, :trusted))

      spam_marked_article_owner = create(:user)
      spam_marked_article = create(:article, user: spam_marked_article_owner, published: false,
                                             automod_label: "clear_and_obvious_spam", marked_as_spam_at: Time.current)
      AuditLog.create!(
        user_id: mascot.id,
        category: Appeals::Resolver::AUTOMATIC_BLOCK_CATEGORY,
        slug: "automatic_suspended",
        data: { "target_user_id" => spam_marked_article_owner.id,
                "unpublished_article_ids" => [spam_marked_article.id] },
      )
      spam_marked_article_appeal = create(:flag_appeal, user: spam_marked_article_owner,
                                                        appealable: spam_marked_article)

      spam_marked_user_appeal = create_auto_flagged_appeal
      create(:article, user: spam_marked_user_appeal.user, published: false, marked_as_spam_at: Time.current)

      own_flagged_article = create(:article, user: bot, automod_label: "clear_and_obvious_spam")
      self_appeal = create(:flag_appeal, user: bot, appealable: own_flagged_article)

      [human_ban_appeal, spammer_noted_appeal, human_vomit_appeal, confirmed_article_vomit_appeal,
       human_article_vomit_appeal, spam_marked_article_appeal, spam_marked_user_appeal,
       self_appeal].each do |blocked_appeal|
        patch api_flag_appeal_path(blocked_appeal), params: { resolution: "approve" }.to_json, headers: headers
        expect(response).to have_http_status(:unprocessable_entity)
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
