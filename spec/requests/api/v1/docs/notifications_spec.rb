require "rails_helper"
require "swagger_helper"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName

RSpec.describe "Api::V1::Docs::Notifications" do
  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:api_secret) { create(:api_secret) }

  describe "GET /notifications/count" do
    path "/api/notifications/count" do
      get "Unread notifications count" do
        tags "notifications"
        description(<<-DESCRIBE.strip)
        Retrieve the authenticated user's count of unread notifications, as the navigation bell shows it.

        - Requires the user's `api-key` or a delegated Bearer token. With a Bearer token, the user is the one its owner claim names.
        - Delegated callers should mint the token with the `notifications:read` scope. As on every delegated endpoint, the delegation service authorizes the scope.
        DESCRIBE
        operationId "getNotificationsCount"
        produces "application/json"

        response "200", "The unread count" do
          let(:"api-key") { api_secret.secret }
          schema type: :object, required: %w[count], properties: { count: { type: :integer, minimum: 0 } }
          add_examples
          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { "invalid" }
          add_examples
          run_test!
        end
      end
    end
  end
end
# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/EmptyExampleGroup
