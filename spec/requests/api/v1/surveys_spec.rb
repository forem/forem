require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::Surveys" do
  before_all { RequestStore.clear! }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let_it_be(:voters) { create_list(:user, 3, :without_profile, profile_image: nil) }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:auth_headers) { headers.merge({ "api-key" => api_secret.secret }) }

  it "creates a private draft and only clears draft status when explicitly launched" do
    FeatureFlag.enable(:survey_drafts)
    user.add_role(:admin)
    post api_surveys_path,
         params: { survey: { title: "Draft survey", draft: true, active: true } }, headers: auth_headers
    expect(response).to have_http_status(:created)
    expect(response.parsed_body).to include("draft" => true, "active" => false)
    path = api_survey_path(response.parsed_body.fetch("id"))

    patch path, params: { survey: { active: true } }, headers: auth_headers
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("draft" => false, "active" => true)

    patch path, params: { survey: { active: false, draft: true } }, headers: auth_headers
    expect(response.parsed_body).to include("draft" => false, "active" => false)
  end

  it "refuses drafts before rollout and rejects an explicit null draft value" do
    user.add_role(:admin)
    post api_surveys_path, params: { survey: { title: "Unavailable", draft: true } }, headers: auth_headers
    expect(response).to have_http_status(:unprocessable_entity)

    FeatureFlag.enable(:survey_drafts)
    post api_surveys_path,
         params: { survey: { title: "Invalid draft value", draft: nil } }, headers: auth_headers, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
  end

  describe "GET /api/surveys" do
    context "when unauthenticated" do
      it "returns unauthorized" do
        get api_surveys_path, headers: headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated but not admin" do
      it "returns unauthorized" do
        get api_surveys_path, headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated" do
      before { user.add_role(:admin) }

      it "returns active/inactive surveys with expected fields, filters, and paginates", :aggregate_failures do
        create(:survey, active: true, title: "Active Survey")
        create(:survey, active: false, title: "Inactive Survey")

        get api_surveys_path, headers: auth_headers
        expect(response).to have_http_status(:ok)

        json_response = response.parsed_body
        expect(json_response.size).to eq(2)
        expect(json_response.first).to include(
          "id", "title", "slug", "type_of", "active",
          "display_title", "allow_resubmission",
          "survey_type_of", "created_at", "updated_at"
        )

        get api_surveys_path, params: { active: true }, headers: auth_headers
        expect(response).to have_http_status(:ok)

        json_response = response.parsed_body
        expect(json_response.size).to eq(1)
        expect(json_response.first["title"]).to eq("Active Survey")

        get api_surveys_path, params: { active: false }, headers: auth_headers
        expect(response).to have_http_status(:ok)

        json_response = response.parsed_body
        expect(json_response.size).to eq(1)
        expect(json_response.first["title"]).to eq("Inactive Survey")

        get api_surveys_path, params: { per_page: 1 }, headers: auth_headers
        expect(response).to have_http_status(:ok)

        json_response = response.parsed_body
        expect(json_response.size).to eq(1)
      end

      it "returns empty array when no surveys exist" do
        get api_surveys_path, headers: auth_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq([])
      end
    end
  end

  describe "GET /api/surveys/:id_or_slug" do
    context "when unauthenticated" do
      it "returns unauthorized" do
        get api_survey_path(1), headers: headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated but not admin" do
      it "returns unauthorized" do
        get api_survey_path(1), headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated" do
      before { user.add_role(:admin) }

      let(:survey) { create(:survey, title: "Test Survey") }
      let(:poll) do
        create(:poll, survey: survey, article: nil, prompt_markdown: "What do you think?")
      end

      it "returns survey by id, slug, old_slug, and when inactive with nested polls and options",
         :aggregate_failures do
        poll
        get api_survey_path(survey.id), headers: auth_headers
        expect(response).to have_http_status(:ok)

        json_response = response.parsed_body
        expect(json_response["id"]).to eq(survey.id)
        expect(json_response["title"]).to eq("Test Survey")
        expect(json_response["polls"]).to be_an(Array)
        expect(json_response["polls"].size).to eq(1)

        poll_json = json_response["polls"].first
        expect(poll_json["id"]).to eq(poll.id)
        expect(poll_json["prompt_markdown"]).to eq("What do you think?")
        expect(poll_json["poll_options"]).to be_an(Array)
        expect(poll_json["poll_options"].size).to eq(poll.poll_options.count)
        expect(poll_json).to include(
          "id", "prompt_markdown", "prompt_html", "type_of",
          "position", "poll_votes_count", "poll_skips_count",
          "poll_options_count", "scale_min", "scale_max",
          "poll_type_of", "created_at", "updated_at"
        )
        expect(poll_json["poll_options"].first).to include(
          "id", "markdown", "processed_html", "position",
          "poll_votes_count", "supplementary_text"
        )

        get api_survey_path(survey.slug), headers: auth_headers
        expect(response).to have_http_status(:ok)

        json_response = response.parsed_body
        expect(json_response["id"]).to eq(survey.id)

        old_slug = survey.slug
        survey.update!(slug: "new-slug-#{SecureRandom.hex(4)}")
        survey.reload

        get api_survey_path(old_slug), headers: auth_headers
        expect(response).to have_http_status(:ok)

        json_response = response.parsed_body
        expect(json_response["id"]).to eq(survey.id)

        survey.update!(active: false)
        get api_survey_path(survey.id), headers: auth_headers
        expect(response).to have_http_status(:ok)

        json_response = response.parsed_body
        expect(json_response["active"]).to be(false)
      end

      it "returns 404 for nonexistent survey" do
        get api_survey_path("nonexistent"), headers: auth_headers
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "GET /api/surveys/:id_or_slug/poll_votes" do
    context "when unauthenticated" do
      it "returns unauthorized" do
        get poll_votes_api_survey_path(1), headers: headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated but not admin" do
      it "returns unauthorized" do
        get poll_votes_api_survey_path(1), headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated" do
      let(:survey) { create(:survey) }
      let(:poll) { create(:poll, survey: survey, article: nil) }
      let(:voter) { voters.first }

      before { user.add_role(:admin) }

      it "returns poll votes with expected fields, handles empty, pagination, negative per_page, and after cursor",
         :aggregate_failures do
        poll
        get poll_votes_api_survey_path(survey.id), headers: auth_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq([])

        first_vote = create(:poll_vote, poll: poll, poll_option: poll.poll_options.first, user: voter)
        get poll_votes_api_survey_path(survey.id), headers: auth_headers
        expect(response).to have_http_status(:ok)
        json_response = response.parsed_body
        expect(json_response).to be_an(Array)
        expect(json_response.size).to eq(1)
        vote_json = json_response.first
        expect(vote_json).to include(
          "type_of", "id", "poll_id", "poll_option_id", "user_id",
          "user_email", "session_start", "created_at"
        )
        expect(vote_json["poll_id"]).to eq(poll.id)
        expect(vote_json["user_id"]).to eq(voter.id)

        get poll_votes_api_survey_path(survey.id), params: { per_page: -1 }, headers: auth_headers
        expect(response).to have_http_status(:ok)

        second_vote = create(:poll_vote, poll: poll, poll_option: poll.poll_options.first, user: voters.second)
        third_vote = create(:poll_vote, poll: poll, poll_option: poll.poll_options.first, user: voters.third)

        get poll_votes_api_survey_path(survey.id), params: { per_page: 2 }, headers: auth_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.pluck("id")).to eq([first_vote.id, second_vote.id])

        get poll_votes_api_survey_path(survey.id),
            params: { after: first_vote.id },
            headers: auth_headers
        expect(response).to have_http_status(:ok)

        returned_ids = response.parsed_body.pluck("id")
        expect(returned_ids).to include(second_vote.id, third_vote.id)
        expect(returned_ids).not_to include(first_vote.id)
      end

      it "returns 404 for nonexistent survey" do
        get poll_votes_api_survey_path("nonexistent"), headers: auth_headers
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "GET /api/surveys/:id_or_slug/poll_text_responses" do
    context "when unauthenticated" do
      it "returns unauthorized" do
        get poll_text_responses_api_survey_path(1), headers: headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated but not admin" do
      it "returns unauthorized" do
        get poll_text_responses_api_survey_path(1), headers: auth_headers
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when authenticated" do
      let(:survey) { create(:survey) }
      let(:text_poll) { create(:poll, :text_input, survey: survey, article: nil) }
      let(:voter) { voters.first }

      before { user.add_role(:admin) }

      it "returns text responses with expected fields, handles empty, pagination, and after cursor",
         :aggregate_failures do
        text_poll
        get poll_text_responses_api_survey_path(survey.id), headers: auth_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq([])

        first_response = create(:poll_text_response, poll: text_poll, user: voter, text_content: "Great survey!")
        get poll_text_responses_api_survey_path(survey.id), headers: auth_headers
        expect(response).to have_http_status(:ok)
        json_response = response.parsed_body
        expect(json_response).to be_an(Array)
        expect(json_response.size).to eq(1)
        text_json = json_response.first
        expect(text_json).to include(
          "type_of", "id", "poll_id", "user_id", "text_content",
          "user_email", "session_start", "created_at"
        )
        expect(text_json["text_content"]).to eq("Great survey!")

        second_response = create(:poll_text_response, poll: text_poll, user: voters.second, text_content: "Another")
        third_response = create(:poll_text_response, poll: text_poll, user: voters.third, text_content: "Third")

        get poll_text_responses_api_survey_path(survey.id), params: { per_page: 2 }, headers: auth_headers
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.pluck("id")).to eq([first_response.id, second_response.id])

        get poll_text_responses_api_survey_path(survey.id),
            params: { after: first_response.id },
            headers: auth_headers
        expect(response).to have_http_status(:ok)

        returned_ids = response.parsed_body.pluck("id")
        expect(returned_ids).to include(second_response.id, third_response.id)
        expect(returned_ids).not_to include(first_response.id)
      end

      it "returns 404 for nonexistent survey" do
        get poll_text_responses_api_survey_path("nonexistent"), headers: auth_headers
        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
