require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "SurveysController" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:survey, refind: true) { create(:survey, allow_resubmission: true) }
  let_it_be(:poll1) { create(:poll, survey: survey, type_of: :single_choice) }
  let_it_be(:poll2) { create(:poll, survey: survey, type_of: :text_input) }
  let_it_be(:option1) { create(:poll_option, poll: poll1, markdown: "Option 1") }

  before do
    sign_in user
  end

  context "with a draft survey" do
    let(:survey) { create(:survey, draft: true) }
    let(:poll1) { create(:poll, survey: survey, type_of: :single_choice) }
    let(:poll2) { create(:poll, survey: survey, type_of: :text_input) }
    let(:option1) { create(:poll_option, poll: poll1, markdown: "Option 1") }

    before { FeatureFlag.enable(:survey_drafts) }

    it "does not show the survey, poll, or current user's responses" do
      survey
      FeatureFlag.disable(:survey_drafts)

      get survey_path(survey.slug)
      expect(response).to have_http_status(:not_found)
      expect(response.headers.fetch("Cache-Control")).to include("no-store")

      get poll_vote_path(poll1)
      expect(response).to have_http_status(:not_found)
      expect(response.headers.fetch("Cache-Control")).to include("no-store")

      get votes_survey_path(survey)
      expect(response).to have_http_status(:not_found)
      expect(response.headers.fetch("Cache-Control")).to include("no-store")
    end

    it "does not collect votes, skips, text responses, or completions" do
      option1
      poll2
      multi_poll = create(:poll, survey: survey, type_of: :multiple_choice)
      multi_option = create(:poll_option, poll: multi_poll, markdown: "Multi option")
      expect do
        post poll_votes_path, params: { poll_vote: { poll_option_id: option1.id } }
        expect(response).to have_http_status(:not_found)
        post poll_votes_path, params: { poll_vote: { poll_option_ids: [multi_option.id] } }
        expect(response).to have_http_status(:not_found)
        post poll_skips_path, params: { poll_skip: { poll_id: poll1.id } }
        expect(response).to have_http_status(:not_found)
        post poll_poll_text_responses_path(poll2), params: { poll_text_response: { text_content: "Answer" } }
        expect(response).to have_http_status(:not_found)
      end.not_to change { [PollVote.count, PollSkip.count, PollTextResponse.count, SurveyCompletion.count] }
    end
  end

  describe "GET /survey/:slug" do
    it "keeps the public URL private at the edge before launch and after closing", :aggregate_failures do
      FeatureFlag.enable(:survey_drafts)
      draft = create(:survey, draft: true)
      sign_out user
      path = survey_path(draft.slug)

      get path
      expect(response).to have_http_status(:not_found)
      expect(response.headers.fetch("Cache-Control")).to include("private", "no-store")

      draft.update!(active: true)
      get path
      expect(response).to have_http_status(:ok)

      draft.update!(active: false)
      get path, params: { i: "i" }
      expect(response).to have_http_status(:not_found)
      expect(response.headers.fetch("Cache-Control")).to include("private", "no-store")
    end

    it "renders the show page for an active survey" do
      get "/survey/#{survey.slug}"
      expect(response).to have_http_status(:ok)
    end

    it "redirects when using an old slug" do
      old_slug = survey.slug
      survey.update(slug: "new-slug")

      get "/survey/#{old_slug}"
      expect(response).to redirect_to("/survey/new-slug")
      expect(response).to have_http_status(:moved_permanently)
    end

    it "redirects when using an old old slug" do
      slug1 = survey.slug
      survey.update(slug: "slug-2")
      survey.update(slug: "slug-3")

      get "/survey/#{slug1}"
      expect(response).to redirect_to("/survey/slug-3")
      expect(response).to have_http_status(:moved_permanently)
    end

    it "returns 404 for non-existent survey" do
      get "/survey/non-existent-slug"
      expect(response).to have_http_status(:not_found)
      expect(response.headers.fetch("Cache-Control")).to include("private", "no-store")
    end

    it "returns 404 for inactive survey" do
      survey.update(active: false)
      get "/survey/#{survey.slug}"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /surveys/:id/votes" do
    context "when user has not completed the survey" do
      it "returns empty votes and allows submission" do
        # Ensure polls are created
        expect(poll1).to be_persisted
        expect(poll2).to be_persisted

        get "/surveys/#{survey.id}/votes"

        expect(response).to have_http_status(:ok)
        json_response = response.parsed_body

        expect(json_response["votes"]).to be_empty
        expect(json_response["can_submit"]).to be true
        expect(json_response["completed"]).to be false
        expect(json_response["allow_resubmission"]).to be true
      end
    end

    context "when user has completed the survey with resubmission allowed" do
      before do
        # Create votes for the user to complete the survey
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
        create(:poll_text_response, user: user, poll: poll2, text_content: "Test response", session_start: 1)
      end

      it "returns empty votes for new session and allows resubmission" do
        get "/surveys/#{survey.id}/votes"

        expect(response).to have_http_status(:ok)
        json_response = response.parsed_body

        expect(json_response["votes"]).to be_empty
        expect(json_response["can_submit"]).to be true
        expect(json_response["completed"]).to be true
        expect(json_response["allow_resubmission"]).to be true
        expect(json_response["new_session"]).to be_present
      end
    end

    context "when user has completed the survey with resubmission not allowed" do
      before do
        survey.update!(allow_resubmission: false)
        # Create votes for the user to complete the survey
        create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
        create(:poll_text_response, user: user, poll: poll2, text_content: "Test response", session_start: 1)
      end

      it "returns existing votes and prevents resubmission" do
        get "/surveys/#{survey.id}/votes"

        expect(response).to have_http_status(:ok)
        json_response = response.parsed_body

        expect(json_response["votes"]).to include(poll1.id.to_s => option1.id)
        expect(json_response["votes"]).to include(poll2.id.to_s => "Test response")
        expect(json_response["can_submit"]).to be false
        expect(json_response["completed"]).to be true
        expect(json_response["allow_resubmission"]).to be false
      end

      it "returns an array of option IDs for multiple-choice polls" do
        mc_poll = create(:poll, :multiple_choice, survey: survey)
        mc_opt1 = mc_poll.poll_options.first
        mc_opt2 = mc_poll.poll_options.second
        create(:poll_vote, user: user, poll: mc_poll, poll_option: mc_opt1, session_start: 1)
        create(:poll_vote, user: user, poll: mc_poll, poll_option: mc_opt2, session_start: 1)

        get "/surveys/#{survey.id}/votes"

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["votes"][mc_poll.id.to_s]).to contain_exactly(mc_opt1.id, mc_opt2.id)
      end
    end
  end
end
