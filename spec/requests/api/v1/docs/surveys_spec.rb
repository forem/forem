require "rails_helper"
require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName

RSpec.describe "Api::V1::Docs::Surveys" do
  let_it_be(:user) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let_it_be(:draft_user) do
    u = create(:user, :without_profile, :single_resource_admin, resource: Survey, profile_image: nil)
    SubPermissions.update_grant(user: u, resource_type: "Survey",
                                sub_permissions: SubPermissions.build(allow: ["manage_own_drafts"]))
    u
  end
  let_it_be(:draft_api_secret) { create(:api_secret, user: draft_user) }
  let_it_be(:voter) { create(:user, :without_profile, profile_image: nil) }

  let(:Accept) { "application/vnd.forem.api-v1+json" }
  let(:draft_only_key) { draft_api_secret.secret }

  before { FeatureFlag.enable(:survey_drafts) }

  describe "GET /api/surveys" do
    path "/api/surveys" do
      get "List surveys" do
        tags "surveys"
        description(<<~DESCRIBE.strip)
          Retrieve a list of surveys configured on the platform.

          ### Surveys Overview:
          - Surveys are admin-defined questionnaires consisting of multiple choice or text polls.
          - Requires survey admin access. Restricted editors only see their own drafts.
          - Supports standard pagination controls and active status filtering.
        DESCRIBE
        operationId "getSurveys"
        produces "application/json"
        parameter "$ref": "#/components/parameters/pageParam"
        parameter "$ref": "#/components/parameters/perPageParam30to1000"
        parameter name: :active, in: :query, required: false,
                  description: "Filter by active status. Omit to return all surveys.",
                  schema: { type: :boolean }

        response "200", "A list of surveys" do
          let(:"api-key") { api_secret.secret }

          before do
            create_list(:survey, 2)
          end

          schema type: :array,
                 items: { "$ref": "#/components/schemas/Survey" }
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

  describe "GET /api/surveys/{id_or_slug}" do
    let(:survey) { create(:survey, title: "Test Survey") }

    path "/api/surveys/{id_or_slug}" do
      get "A survey with polls" do
        tags "surveys"
        description(<<~DESCRIBE.strip)
          Retrieve a single survey (by ID or slug) with its nested structure.

          ### Nested Format Details:
          - Returns the target Survey object including all associated Polls, multiple choice options, and configuration states.
          - Requires survey admin access. Restricted editors can preview only their own drafts.
        DESCRIBE
        operationId "getSurveyByIdOrSlug"
        produces "application/json"

        parameter name: :id_or_slug, in: :path, required: true,
                  description: "The ID or slug of the survey.",
                  schema: { type: :string },
                  example: "community-pulse-2026"

        response "200", "A survey with nested polls and options" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { survey.slug }

          before { create(:poll, survey: survey, article: nil, prompt_markdown: "What do you think?") }

          schema "$ref": "#/components/schemas/SurveyWithPolls"
          add_examples

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { "invalid" }
          let(:id_or_slug) { survey.slug }
          add_examples

          run_test!
        end

        response "404", "Not found" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { "nonexistent-slug" }

          add_examples

          run_test!
        end
      end
    end
  end

  describe "GET /api/surveys/{id_or_slug}/poll_votes" do
    let(:survey) { create(:survey) }
    let(:poll) { create(:poll, survey: survey, article: nil) }

    path "/api/surveys/{id_or_slug}/poll_votes" do
      get "Survey poll votes" do
        tags "surveys"
        description(<<~DESCRIBE.strip)
          Retrieve multiple-choice poll votes for a specific survey.

          ### Cursor Pagination Tip:
          - Uses cursor-based pagination to safely stream high volumes of voting records.
          - Specify the `after` query parameter with the last retrieved record ID to get the next page.
          - Requires full survey admin access. Draft-only access does not include responses.
        DESCRIBE
        operationId "getSurveyPollVotes"
        produces "application/json"

        parameter name: :id_or_slug, in: :path, required: true,
                  description: "The ID or slug of the survey.",
                  schema: { type: :string }
        parameter "$ref": "#/components/parameters/perPageParam30to1000"
        parameter name: :after, in: :query, required: false,
                  description: "Return only votes with an ID greater than this value.",
                  schema: { type: :integer },
                  example: 42

        response "200", "Poll votes" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { survey.id }

          before { create(:poll_vote, poll: poll, poll_option: poll.poll_options.first, user: voter) }

          schema type: :array,
                 items: { "$ref": "#/components/schemas/PollVote" }
          add_examples

          run_test!
        end

        response "403", "Draft-only access cannot read poll votes" do
          let(:"api-key") { draft_only_key }
          let(:id_or_slug) { survey.id }

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { "invalid" }
          let(:id_or_slug) { survey.id }
          add_examples

          run_test!
        end

        response "404", "Not found" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { "nonexistent" }

          add_examples

          run_test!
        end
      end
    end
  end

  describe "GET /api/surveys/{id_or_slug}/poll_text_responses" do
    let(:survey) { create(:survey) }
    let(:text_poll) { create(:poll, :text_input, survey: survey, article: nil) }

    path "/api/surveys/{id_or_slug}/poll_text_responses" do
      get "Survey poll text responses" do
        tags "surveys"
        description(<<~DESCRIBE.strip)
          Retrieve free-text poll responses for a specific survey.

          ### Integration & Cursor Tip:
          - Fetches written user answers for text-input questions.
          - Uses cursor-based pagination (`after` query param) to stream responses.
          - Requires full survey admin access. Draft-only access does not include responses.
        DESCRIBE
        operationId "getSurveyPollTextResponses"
        produces "application/json"

        parameter name: :id_or_slug, in: :path, required: true,
                  description: "The ID or slug of the survey.",
                  schema: { type: :string }
        parameter "$ref": "#/components/parameters/perPageParam30to1000"
        parameter name: :after, in: :query, required: false,
                  description: "Return only text responses with an ID greater than this value.",
                  schema: { type: :integer },
                  example: 42

        response "200", "Poll text responses" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { survey.id }

          before { create(:poll_text_response, poll: text_poll, user: voter, text_content: "Great survey!") }

          schema type: :array,
                 items: { "$ref": "#/components/schemas/PollTextResponse" }
          add_examples

          run_test!
        end

        response "403", "Draft-only access cannot read text responses" do
          let(:"api-key") { draft_only_key }
          let(:id_or_slug) { survey.id }

          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { "invalid" }
          let(:id_or_slug) { survey.id }
          add_examples

          run_test!
        end

        response "404", "Not found" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { "nonexistent" }

          add_examples

          run_test!
        end
      end
    end
  end

  describe "POST /api/surveys" do
    path "/api/surveys" do
      post "Create a survey" do
        tags "surveys"
        description "Create a survey with optional polls and options. " \
                    "Set draft to true to keep it private until launch. Restricted editors can only create drafts."
        consumes "application/json"
        produces "application/json"
        parameter name: :survey_input, in: :body,
                  description: "Survey properties to create.",
                  schema: { "$ref": "#/components/schemas/SurveyInput" }

        response "201", "Created" do
          let(:"api-key") { api_secret.secret }
          let(:survey_input) do
            {
              survey: {
                title: "RSWAG Survey",
                type_of: "fun",
                polls: [
                  {
                    prompt_markdown: "What is your favorite pet?",
                    type_of: "single_choice",
                    poll_options: [
                      { markdown: "Dog" },
                      { markdown: "Cat" },
                    ]
                  },
                ]
              }
            }
          end

          schema "$ref": "#/components/schemas/SurveyWithPolls"
          add_examples
          run_test!
        end

        response "403", "Draft-only access cannot request a non-draft survey" do
          let(:"api-key") { draft_only_key }
          let(:survey_input) { { survey: { title: "New survey", draft: false } } }

          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:survey_input) { { survey: { title: "" } } }
          add_examples
          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { "invalid" }
          let(:survey_input) { { survey: { title: "RSWAG Survey" } } }
          add_examples
          run_test!
        end
      end
    end
  end

  describe "PATCH /api/surveys/{id_or_slug}" do
    let(:survey) { create(:survey) }

    path "/api/surveys/{id_or_slug}" do
      patch "Update a survey" do
        tags "surveys"
        description "Update a survey, including its polls and options. " \
                    "Full survey admins can launch a draft with active set to true. " \
                    "Restricted editors can only edit their own drafts and cannot set distribution options."
        consumes "application/json"
        produces "application/json"
        parameter name: :id_or_slug, in: :path, required: true,
                  description: "The ID or slug of the survey.",
                  schema: { type: :string }
        parameter name: :survey_input, in: :body,
                  description: "Survey properties to update.",
                  schema: { "$ref": "#/components/schemas/SurveyInput" }

        response "200", "Successful" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { survey.id }
          let(:survey_input) { { survey: { title: "Updated RSWAG Survey" } } }

          schema "$ref": "#/components/schemas/SurveyWithPolls"
          add_examples
          run_test!
        end

        response "403", "Draft-only access cannot launch or configure distribution" do
          let(:survey) { create(:survey, draft: true, draft_author: draft_user) }
          let(:"api-key") { draft_only_key }
          let(:id_or_slug) { survey.id }
          let(:survey_input) { { survey: { active: true } } }

          run_test!
        end

        response "404", "Not Found" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { "nonexistent" }
          let(:survey_input) { { survey: { title: "Update" } } }
          add_examples
          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { "invalid" }
          let(:id_or_slug) { survey.id }
          let(:survey_input) { { survey: { title: "Updated RSWAG Survey" } } }
          add_examples
          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { survey.id }
          let(:survey_input) { { survey: { title: "" } } }
          add_examples
          run_test!
        end
      end
    end
  end

  describe "DELETE /api/surveys/{id_or_slug}" do
    let(:survey) { create(:survey) }

    path "/api/surveys/{id_or_slug}" do
      delete "Delete a survey" do
        tags "surveys"
        description "Delete an existing survey. Requires full survey admin access."
        produces "application/json"
        parameter name: :id_or_slug, in: :path, required: true,
                  description: "The ID or slug of the survey.",
                  schema: { type: :string }

        response "204", "No Content" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { survey.id }
          run_test!
        end

        response "403", "Draft-only access cannot delete surveys" do
          let(:"api-key") { draft_only_key }
          let(:id_or_slug) { survey.id }

          run_test!
        end

        response "404", "Not Found" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { "nonexistent" }
          run_test!
        end

        response "401", "Unauthorized" do
          let(:"api-key") { "invalid" }
          let(:id_or_slug) { survey.id }
          run_test!
        end

        response "422", "Unprocessable Entity" do
          let(:"api-key") { api_secret.secret }
          let(:id_or_slug) { survey.id }
          before do
            relation = Survey.all
            allow(Survey).to receive(:all).and_return(relation)
            allow(relation).to receive(:find_by).with(id: survey.id.to_s).and_return(survey)
            allow(survey).to receive(:destroy) do
              survey.errors.add(:base, "Could not delete")
              false
            end
          end

          run_test!
        end
      end
    end
  end
end

# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/EmptyExampleGroup
