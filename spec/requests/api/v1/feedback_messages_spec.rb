# spec/requests/api/v1/feedback_messages_spec.rb
require "rails_helper"

RSpec.describe "Api::V1::FeedbackMessages" do
  let!(:v1_headers) do
    {
      "Content-Type" => "application/json",
      "Accept" => "application/vnd.forem.api-v1+json"
    }
  end

  let!(:feedback_message) { create(:feedback_message) }

  shared_context "when user is authorized" do
    let(:api_secret) { create(:api_secret) }
    let(:user) { api_secret.user }
    let(:auth_header) { v1_headers.merge({ "api-key" => api_secret.secret }) }

    before { user.add_role(:admin) }
  end

  describe "PATCH/PUT /api/v1/feedback_messages/:id" do
    let(:params) do
      {
        feedback_message: {
          status: "Resolved"
        }
      }
    end

    context "when unauthenticated" do
      it "returns unauthorized" do
        patch api_feedback_message_path(feedback_message),
              params: params.to_json,
              headers: v1_headers

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated but not authorized" do
      let(:non_admin_secret) { create(:api_secret) }
      let(:non_auth_header)  { v1_headers.merge("api-key" => non_admin_secret.secret) }

      it "returns unauthorized" do
        patch api_feedback_message_path(feedback_message),
              params: params.to_json,
              headers: non_auth_header

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authorized" do
      include_context "when user is authorized"

      context "when the feedback message does not exist" do
        it "returns not found" do
          patch api_feedback_message_path(1234),
                params: params.to_json,
                headers: auth_header

          expect(response).to have_http_status(:not_found)
        end
      end

      context "when the feedback message exists" do
        it "updates the feedback message" do
          patch api_feedback_message_path(feedback_message),
                params: params.to_json,
                headers: auth_header

          expect(response).to have_http_status(:ok)
          expect(feedback_message.reload.status).to eq("Resolved")
        end

        # If you handle invalid params or other scenarios, you can add more specs here.
        # e.g., it "returns unprocessable_entity when given invalid params"
      end
    end
  end

  describe "POST /api/feedback_messages" do
    let(:reporter) { create(:user) }
    let(:reporter_secret) { create(:api_secret, user: reporter) }
    let(:reporter_headers) { v1_headers.merge("api-key" => reporter_secret.secret) }
    let(:target_user) { create(:user) }
    let(:valid_payload) do
      {
        reported_url: URL.url(target_user.path),
        reason: "Coordinated spam links",
        evidence_url: "https://example.org/evidence/1"
      }
    end

    before do
      reporter.add_role(:single_resource_admin, SpamReport)
      SubPermissions.update_grant(user: reporter, resource_type: "SpamReport",
                                  sub_permissions: SubPermissions.build(allow: %w[submit]))
      Audit::Subscribe.listen(:admin_api)
    end

    after { Audit::Subscribe.forget(:admin_api) }

    it "creates an attributed profile report, logs an audit entry once, and returns 200 on retry",
       :aggregate_failures do
      post api_feedback_messages_path, params: valid_payload.to_json, headers: reporter_headers
      expect(response).to have_http_status(:created)
      report_id = response.parsed_body.fetch("id")
      expect(AuditLog.where(user_id: reporter.id, slug: "api_spam_report_create").count).to eq(1)

      post api_feedback_messages_path, params: valid_payload.to_json, headers: reporter_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("id" => report_id)
      expect(AuditLog.where(user_id: reporter.id, slug: "api_spam_report_create").count).to eq(1)
    end

    it "supports organization articles and rejects unpublished articles, unregistered users, and invalid evidence",
       :aggregate_failures do
      org = create(:organization)
      org_article = create(:article, organization: org)
      post api_feedback_messages_path,
           params: { reported_url: URL.url(org_article.path), reason: "Org spam" }.to_json,
           headers: reporter_headers
      expect(response).to have_http_status(:created)

      draft_article = create(:article, published: false)
      post api_feedback_messages_path,
           params: { reported_url: URL.url(draft_article.path), reason: "Draft" }.to_json,
           headers: reporter_headers
      expect(response).to have_http_status(:unprocessable_entity)

      unregistered = create(:user, registered: false)
      post api_feedback_messages_path,
           params: { reported_url: URL.url(unregistered.path), reason: "Unregistered" }.to_json,
           headers: reporter_headers
      expect(response).to have_http_status(:unprocessable_entity)

      post api_feedback_messages_path,
           params: { reported_url: URL.url(target_user.path), reason: "Bad link",
                     evidence_url: "http://example.org/plain-http" }.to_json,
           headers: reporter_headers
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "enforces super-admin-only override, blocks regular admins without a grant, cookie auth, and suspended users",
       :aggregate_failures do
      regular_admin = create(:user, :admin)
      regular_admin_headers = v1_headers.merge("api-key" => create(:api_secret, user: regular_admin).secret)
      post api_feedback_messages_path, params: valid_payload.to_json, headers: regular_admin_headers
      expect(response).to have_http_status(:unauthorized)

      super_admin = create(:user, :super_admin)
      super_admin_headers = v1_headers.merge("api-key" => create(:api_secret, user: super_admin).secret)
      post api_feedback_messages_path, params: valid_payload.to_json, headers: super_admin_headers
      expect(response).to have_http_status(:created)

      sign_in reporter
      post api_feedback_messages_path, params: valid_payload.to_json, headers: v1_headers
      expect(response).to have_http_status(:unauthorized)

      reporter.add_role(:suspended)
      post api_feedback_messages_path, params: valid_payload.to_json, headers: reporter_headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "rate-limits new submissions with 429 while still allowing duplicate retries", :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(Settings::RateLimit).to receive_messages(api_spam_report_creation: 1,
                                                     api_spam_report_creation_window_seconds: 600)

      post api_feedback_messages_path, params: valid_payload.to_json, headers: reporter_headers
      expect(response).to have_http_status(:created)

      post api_feedback_messages_path, params: valid_payload.to_json, headers: reporter_headers
      expect(response).to have_http_status(:ok)

      other_target = create(:user)
      post api_feedback_messages_path,
           params: { reported_url: URL.url(other_target.path), reason: "Second report" }.to_json,
           headers: reporter_headers
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"]).to eq(600)
    end

    it "escapes untrusted reporter text when rendered in the admin moderation queue" do
      payload = {
        reported_url: URL.url(target_user.path),
        reason: "<script>alert('xss')</script>",
        evidence_url: "https://example.org/evidence?x=1"
      }
      post api_feedback_messages_path, params: payload.to_json, headers: reporter_headers
      expect(response).to have_http_status(:created)

      sign_in create(:user, :super_admin)
      get admin_reports_path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("<script>alert('xss')</script>")
      expect(response.body).to include("&lt;script&gt;alert(&#39;xss&#39;)&lt;/script&gt;")
    end
  end
end
