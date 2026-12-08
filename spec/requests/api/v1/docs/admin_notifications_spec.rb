require "rails_helper"
require "swagger_helper"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName
# rubocop:disable Layout/LineLength

RSpec.describe "Api::V1::Docs::AdminNotifications" do
  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:api_secret) { create(:api_secret) }
  let(:admin_api_secret) { create(:api_secret, user: create(:user, :super_admin)) }
  let(:recipient) { create(:user) }
  let(:external_notification) do
    Notifications::ExternalNotifications::Send.call(user_ids: [recipient.id], title: "Hi", body_markdown: "Hello").first
  end

  error_schema = {
    type: :object,
    properties: {
      error: { type: :string },
      error_code: { type: :string },
      status: { type: :integer },
      errors: { type: :object, description: "Field errors, on validation_failed." }
    }
  }

  describe "POST /admin/notifications" do
    path "/api/admin/notifications" do
      post "Create notifications (Admin)" do
        tags "notifications", "admin"
        description(<<-DESCRIBE.strip)
        Create an external notification and send it to each listed user, returning its id and each user's notification id. Requires Super Admin credentials.

        - The notification appears on each recipient's notifications page with the title and the markdown rendered as HTML.
        - Users that don't exist are reported as not_found and skipped.
        - Every request creates a new external notification, so repeating a request sends it again.
        DESCRIBE
        operationId "createAdminNotifications"
        consumes "application/json"
        produces "application/json"
        parameter name: :notification_params, in: :body,
                  schema: {
                    type: :object,
                    required: %w[user_ids title body_markdown],
                    properties: {
                      user_ids: { type: :array, items: { type: :integer }, minItems: 1, maxItems: 1_000,
                                  description: "User ids, 1 to 1,000. Duplicates are ignored." },
                      title: { type: :string, maxLength: 250, description: "Plain text." },
                      body_markdown: { type: :string, maxLength: 1000, description: "Markdown body." }
                    }
                  }

        response "201", "Created" do
          let(:"api-key") { admin_api_secret.secret }
          let(:notification_params) do
            { user_ids: [recipient.id, 999_999_999], title: "Your MLH application", body_markdown: "You're **in**!" }
          end
          schema type: :object,
                 required: %w[id results],
                 properties: {
                   id: { type: :integer, description: "The external notification id, for DELETE." },
                   results: {
                     type: :array,
                     items: {
                       type: :object,
                       required: %w[user_id id status],
                       properties: {
                         user_id: { type: :integer },
                         id: { type: :integer, nullable: true, description: "The notification id; null when not_found." },
                         status: { type: :string, enum: %w[created not_found] }
                       }
                     }
                   }
                 }
          add_examples
          run_test!
        end

        response "422", "Invalid parameters" do
          let(:"api-key") { admin_api_secret.secret }
          let(:notification_params) { { user_ids: [recipient.id], body_markdown: "Hi" } }
          schema error_schema
          add_examples
          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { api_secret.secret }
          let(:notification_params) { { user_ids: [recipient.id], title: "Hi", body_markdown: "Hi" } }
          add_examples
          run_test!
        end
      end
    end
  end

  describe "DELETE /admin/notifications/{id}" do
    path "/api/admin/notifications/{id}" do
      delete "Delete notifications (Admin)" do
        tags "notifications", "admin"
        description "Delete an external notification and every notification sent from it. Requires Super Admin credentials."
        operationId "deleteAdminNotifications"
        produces "application/json"
        parameter name: :id, in: :path, required: true, schema: { type: :integer },
                  description: "The external notification id returned on create."

        response "204", "Deleted" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { external_notification.id }
          run_test!
        end

        response "404", "Not found" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { 999_999_999 }
          schema error_schema
          add_examples
          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { api_secret.secret }
          let(:id) { external_notification.id }
          add_examples
          run_test!
        end
      end
    end
  end
end
# rubocop:enable Layout/LineLength
# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/EmptyExampleGroup
