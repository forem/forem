require "rails_helper"
require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName
# rubocop:disable Layout/LineLength

RSpec.describe "Api::V1::Docs::BadgeAchievements" do
  before_all { RequestStore.clear! }

  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:admin_api_secret) { create(:api_secret, user: admin) }
  let_it_be(:non_admin, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:non_admin_api_secret) { create(:api_secret, user: non_admin) }
  let_it_be(:recipient, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:badge, refind: true) { create(:badge) }
  let_it_be(:other_badge, refind: true) { create(:badge) }
  let_it_be(:achievement, refind: true) { create(:badge_achievement, user: recipient, badge: badge) }

  let(:Accept) { "application/vnd.forem.api-v1+json" }

  describe "GET /badge_achievements" do
    path "/api/badge_achievements" do
      get "Retrieve all badge achievements" do
        tags "badge_achievements"
        description "Retrieve a list of all badge achievements (awarded badges) in the system. Requires administrator privileges."
        produces "application/json"
        parameter name: :page, in: :query, required: false,
                  description: "Pagination page index.",
                  schema: { type: :integer }

        response "200", "successful" do
          let(:"api-key") { admin_api_secret.secret }
          schema type: :array, items: { "$ref": "#/components/schemas/BadgeAchievement" }
          add_examples
          run_test!
        end
      end
    end
  end

  describe "POST /api/badge_achievements" do
    path "/api/badge_achievements" do
      post "Create a badge achievement" do
        tags "badge_achievements"
        description "Award a badge to a user. Requires administrator privileges or a restricted BadgeAchievement `award` sub-permission. Restricted `award` grants cannot list or revoke achievements. Successful writes log `api_badge_achievement_create` with the actor and target ids in the admin API audit log.

### Integration Tips:
- **user_id**: The numeric ID of the user receiving the badge.
- **badge_id**: The numeric ID of the badge being awarded.
- **rewarding_context_message_markdown**: Optional personalized message shown in the notification or profile feed to explain why the user was awarded the badge.
- **metadata**: Optional key/value data stored with the achievement for context.
- If the badge cannot be awarded more than once and the user already holds it, the request is rejected with `409 Conflict`, and the conflicting `achievement_id` is included in the response. A `422` is returned for other request errors."
        consumes "application/json"
        produces "application/json"
        parameter name: :achievement_params, in: :body,
                  description: "Badge achievement details.",
                  schema: {
                    type: :object,
                    properties: {
                      badge_achievement: {
                        type: :object,
                        properties: {
                          user_id: { type: :integer },
                          badge_id: { type: :integer },
                          rewarding_context_message_markdown: { type: :string },
                          include_default_description: { type: :boolean },
                          metadata: { type: :object, additionalProperties: true }
                        },
                        required: %w[user_id badge_id]
                      }
                    }
                  }

        response "201", "created" do
          let(:"api-key") { admin_api_secret.secret }
          let(:achievement_params) { { badge_achievement: { user_id: recipient.id, badge_id: other_badge.id, rewarding_context_message_markdown: "Nice job", include_default_description: true } } }
          schema "$ref": "#/components/schemas/BadgeAchievement"
          add_examples
          run_test!
        end

        response "409", "conflict" do
          let(:"api-key") { admin_api_secret.secret }
          let(:achievement_params) { { badge_achievement: { user_id: achievement.user_id, badge_id: achievement.badge_id } } }
          schema type: :object,
                 properties: {
                   errors: { type: :array, items: { type: :string } },
                   achievement_id: {
                     type: :integer,
                     description: "ID of the conflicting achievement awarding the badge to the user."
                   }
                 },
                 required: %w[errors achievement_id]
          add_examples
          run_test!
        end

        response "422", "unprocessable" do
          let(:"api-key") { admin_api_secret.secret }
          let(:achievement_params) { { badge_achievement: { user_id: nil, badge_id: nil } } }
          add_examples
          run_test!
        end

        response "429", "Too Many Requests" do
          let(:"api-key") { admin_api_secret.secret }
          let(:achievement_params) { { badge_achievement: { user_id: recipient.id, badge_id: other_badge.id } } }

          before do
            allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
            allow(Settings::RateLimit).to receive(:api_badge_achievement_creation).and_return(0)
          end

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { non_admin_api_secret.secret }
          let(:achievement_params) { { badge_achievement: { user_id: recipient.id, badge_id: other_badge.id } } }
          run_test!
        end
      end
    end
  end

  describe "GET /api/badge_achievements/{id}" do
    path "/api/badge_achievements/{id}" do
      get "Retrieve a badge achievement's details" do
        tags "badge_achievements"
        description "Retrieve details of a specific badge award/achievement by ID."
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "Badge achievement unique ID.",
                  schema: { type: :integer }

        response "200", "successful" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { achievement.id }
          schema "$ref": "#/components/schemas/BadgeAchievement"
          add_examples
          run_test!
        end
      end
    end
  end

  describe "DELETE /api/badge_achievements/{id}" do
    path "/api/badge_achievements/{id}" do
      delete "Delete a badge achievement" do
        tags "badge_achievements"
        description "Revoke a badge award by deleting the badge achievement. Requires administrator privileges or a restricted BadgeAchievement `revoke` sub-permission. Successful writes log `api_badge_achievement_destroy` with the actor and target ids in the admin API audit log."
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "Badge achievement unique ID to delete.",
                  schema: { type: :integer }

        response "204", "no content" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { achievement.id }
          add_examples
          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { non_admin_api_secret.secret }
          let(:id) { achievement.id }
          run_test!
        end
      end
    end
  end
end

# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/EmptyExampleGroup
# rubocop:enable Layout/LineLength
