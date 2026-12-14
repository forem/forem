require "rails_helper"
require "swagger_helper"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/ScatteredSetup
# rubocop:disable RSpec/VariableName
# rubocop:disable Layout/LineLength

RSpec.describe "Api::V1::Docs::FlagAppeals" do
  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:bot) { create(:user) }
  let(:bot_api_secret) { create(:api_secret, user: bot) }
  let(:flagged_user) { create(:user, :spam) }
  let!(:appeal) { create(:flag_appeal, user: flagged_user, appealable: flagged_user) }

  def grant_clauses(*clauses)
    bot.add_role(:single_resource_admin, FlagAppeal)
    SubPermissions.update_grant(user: bot, resource_type: "FlagAppeal",
                                sub_permissions: SubPermissions.build(allow: clauses))
  end

  describe "PATCH /api/flag_appeals/{id}" do
    path "/api/flag_appeals/{id}" do
      patch "Resolve a flag appeal (Admin or FlagAppeal sub-permissions)" do
        tags "flag_appeals", "admin"
        operationId "resolveFlagAppeal"
        description "Approve or reject a pending flag appeal. Restricted FlagAppeal Resource Admins require the matching `reject` or `approve` sub-permission, and restricted `approve` never overrides human moderator bans or flags."
        consumes "application/json"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "Unique flag appeal ID.",
                  schema: { type: :integer }
        parameter name: :appeal_params, in: :body, required: true,
                  schema: {
                    type: :object,
                    properties: {
                      resolution: { type: :string, enum: %w[approve reject] }
                    },
                    required: [:resolution]
                  }

        response "200", "Appeal resolved (or already in requested status)" do
          let(:"api-key") { bot_api_secret.secret }
          let(:id) { appeal.id }
          let(:appeal_params) { { resolution: "reject" } }
          schema type: :object,
                 properties: {
                   id: { type: :integer },
                   status: { type: :string },
                   appealable_type: { type: :string, nullable: true }
                 },
                 required: %i[id status appealable_type]

          before { grant_clauses("reject") }

          run_test! do |response|
            expect(response.parsed_body).to eq(
              "id" => appeal.id,
              "status" => "rejected",
              "appealable_type" => "User",
            )
          end
        end

        response "409", "Conflict (already resolved in opposite status)" do
          let(:"api-key") { bot_api_secret.secret }
          let(:id) { appeal.id }
          let(:appeal_params) { { resolution: "reject" } }

          before do
            grant_clauses("reject")
            appeal.update!(status: :approved)
          end

          run_test!
        end

        response "422", "Unprocessable Entity (invalid resolution or human-applied ban)" do
          let(:"api-key") { bot_api_secret.secret }
          let(:id) { appeal.id }
          let(:appeal_params) { { resolution: "invalid" } }

          before { grant_clauses("reject") }

          run_test!
        end

        response "404", "Not Found" do
          let(:"api-key") { bot_api_secret.secret }
          let(:id) { 999_999_999 }
          let(:appeal_params) { { resolution: "reject" } }

          before { grant_clauses("reject") }

          run_test!
        end

        response "429", "Too Many Requests" do
          let(:"api-key") { bot_api_secret.secret }
          let(:id) { appeal.id }
          let(:appeal_params) { { resolution: "reject" } }

          before do
            grant_clauses("reject")
            allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
            allow(Settings::RateLimit).to receive(:api_flag_appeal_resolution).and_return(0)
          end

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { bot_api_secret.secret }
          let(:id) { appeal.id }
          let(:appeal_params) { { resolution: "approve" } }

          before { grant_clauses("reject") }

          run_test! do
            expect(appeal.reload.open?).to be(true)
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
