require "rails_helper"
require "swagger_helper"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/ScatteredSetup
# rubocop:disable RSpec/VariableName
# rubocop:disable Layout/LineLength

RSpec.describe "Api::V1::Docs::FeedbackMessages" do
  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:admin) { create(:user, :super_admin) }
  let(:admin_api_secret) { create(:api_secret, user: admin) }
  let!(:feedback_msg) { create(:feedback_message) }
  let(:reporter) { create(:user) }
  let(:reporter_api_secret) { create(:api_secret, user: reporter) }

  def grant_submit
    reporter.add_role(:single_resource_admin, SpamReport)
    SubPermissions.update_grant(user: reporter, resource_type: "SpamReport",
                                sub_permissions: SubPermissions.build(allow: %w[submit]))
  end

  describe "POST /api/feedback_messages" do
    let(:article) { create(:article) }
    let(:report_params) { { reported_url: URL.url(article.path), reason: "Spam", evidence_url: "https://example.com/evidence" } }

    before { grant_submit }

    path "/api/feedback_messages" do
      post "Submit a spam report" do
        tags "feedback_messages"
        operationId "createFeedbackMessage"
        description "Submit a spam report with the SpamReport submit sub-permission (or super admin role). The reported URL must be a canonical local profile or published article URL. Repeated reports return the existing ID without consuming rate-limit quota."
        consumes "application/json"
        produces "application/json"
        parameter name: :report_params, in: :body, required: true,
                  schema: {
                    type: :object,
                    properties: {
                      reported_url: { type: :string, format: :uri, description: "Canonical URL of the reported content." },
                      reason: { type: :string },
                      evidence_url: { type: :string, format: :uri, nullable: true, description: "Optional HTTPS URL containing evidence." }
                    },
                    required: %i[reported_url reason]
                  }

        response "201", "Report created" do
          let(:"api-key") { reporter_api_secret.secret }
          schema type: :object, properties: { id: { type: :integer } }, required: [:id]
          context "with evidence" do
            run_test! do |response|
              expect(response.parsed_body.keys).to eq(["id"])
            end
          end

          context "without evidence" do
            let(:report_params) { { reported_url: URL.url(article.path), reason: "Spam" } }

            run_test!
          end
        end

        response "200", "Existing report" do
          let(:"api-key") { reporter_api_secret.secret }
          schema type: :object, properties: { id: { type: :integer } }, required: [:id]
          let!(:existing_report) do
            create(:feedback_message, reporter: reporter, feedback_type: "abuse-reports", category: "spam",
                                      reported_url: report_params.fetch(:reported_url))
          end

          run_test! do |response|
            expect(response.parsed_body).to eq("id" => existing_report.id)
          end
        end

        response "422", "Invalid input" do
          let(:"api-key") { reporter_api_secret.secret }
          let(:report_params) { { reported_url: "not a URL", reason: "Spam" } }
          run_test!
        end

        response "429", "Too Many Requests" do
          let(:"api-key") { reporter_api_secret.secret }

          before do
            allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
            allow(Settings::RateLimit).to receive(:api_spam_report_creation).and_return(0)
          end

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { create(:api_secret).secret }
          context "without a grant" do
            run_test!
          end

          context "with the submit clause unchecked" do
            let(:"api-key") { reporter_api_secret.secret }

            before do
              SubPermissions.update_grant(user: reporter, resource_type: "SpamReport",
                                          sub_permissions: SubPermissions.build(allow: []))
            end

            run_test!
          end
        end
      end
    end
  end

  describe "PATCH /api/feedback_messages/{id}" do
    let(:resolver) { create(:user) }
    let(:resolver_api_secret) { create(:api_secret, user: resolver) }
    let!(:abuse_report) { create(:feedback_message, :abuse_report, status: "Open") }

    def grant_resolve
      resolver.add_role(:single_resource_admin, FeedbackMessage)
      SubPermissions.update_grant(user: resolver, resource_type: "FeedbackMessage",
                                  sub_permissions: SubPermissions.build(allow: %w[resolve]))
    end

    path "/api/feedback_messages/{id}" do
      patch "Update a feedback message's status (Admin or FeedbackMessage:resolve)" do
        tags "feedback_messages", "admin"
        description "Update the status of a user feedback message or abuse report.

### Feedback Messages Overview:
- Feedback messages are submitted by users via support forms or content abuse reporting modals.
- Full Admins and unrestricted FeedbackMessage Resource Admins can update any feedback message status and receive the full record.
- Restricted FeedbackMessage Resource Admins with the `resolve` sub-permission can mark `abuse-reports` as `Resolved` or `Invalid` and receive a minimal `{ id, status }` response."
        consumes "application/json"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "Unique feedback message ID.",
                  schema: { type: :integer }
        parameter name: :feedback_params, in: :body,
                  description: "Feedback parameters containing the status updates.",
                  schema: {
                    type: :object,
                    properties: {
                      feedback_message: {
                        type: :object,
                        properties: {
                          status: { type: :string }
                        },
                        required: [:status]
                      }
                    }
                  }

        response "200", "successful" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { feedback_msg.id }
          let(:feedback_params) { { feedback_message: { status: "Resolved" } } }
          add_examples
          run_test!

          context "with restricted FeedbackMessage resolve sub-permission" do
            let(:"api-key") { resolver_api_secret.secret }
            let(:id) { abuse_report.id }
            let(:feedback_params) { { feedback_message: { status: "Resolved" } } }

            before { grant_resolve }

            run_test! do |response|
              expect(response.parsed_body).to eq("id" => abuse_report.id, "status" => "Resolved")
            end
          end
        end

        response "422", "Unprocessable Entity (invalid status or non-abuse report)" do
          let(:"api-key") { resolver_api_secret.secret }
          let!(:bug_report) { create(:feedback_message, feedback_type: "bug-reports", category: "bug", status: "Open") }
          let(:id) { bug_report.id }
          let(:feedback_params) { { feedback_message: { status: "Resolved" } } }

          before { grant_resolve }

          run_test!
        end

        response "404", "Not Found" do
          let(:"api-key") { resolver_api_secret.secret }
          let(:id) { 999_999_999 }
          let(:feedback_params) { { feedback_message: { status: "Resolved" } } }

          before { grant_resolve }

          run_test!
        end

        response "429", "Too Many Requests" do
          let(:"api-key") { resolver_api_secret.secret }
          let(:id) { abuse_report.id }
          let(:feedback_params) { { feedback_message: { status: "Resolved" } } }

          before do
            grant_resolve
            allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
            allow(Settings::RateLimit).to receive(:api_feedback_message_resolution).and_return(0)
          end

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { reporter_api_secret.secret }
          let(:id) { feedback_msg.id }
          let(:feedback_params) { { feedback_message: { status: "Resolved" } } }
          before { grant_submit }

          run_test! do
            expect(feedback_msg.reload.status).not_to eq("Resolved")
          end
        end
      end
    end
  end
end

# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/ScatteredSetup
# rubocop:enable RSpec/EmptyExampleGroup
# rubocop:enable Layout/LineLength
