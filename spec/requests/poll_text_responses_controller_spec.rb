require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "PollText-responsesController" do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:survey, refind: true) { create(:survey, allow_resubmission: true) }
  let_it_be(:poll, refind: true) { create(:poll, survey: survey, type_of: :text_input) }

  before do
    sign_in user
  end

  describe "POST /polls/:id/poll_text_responses" do
    context "when poll belongs to a survey with resubmission allowed" do
      it "creates a new text response with session_start" do
        expect do
          post "/polls/#{poll.id}/poll_text_responses", params: {
            poll_text_response: {
              text_content: "Test response",
              session_start: 1
            }
          }
        end.to change(PollTextResponse, :count).by(1)

        expect(response).to have_http_status(:ok)

        text_response = PollTextResponse.last
        expect(text_response.user).to eq(user)
        expect(text_response.poll).to eq(poll)
        expect(text_response.text_content).to eq("Test response")
        expect(text_response.session_start).to eq(1)
      end

      it "allows creating multiple responses for the same poll in different sessions" do
        # Create first response
        create(:poll_text_response, user: user, poll: poll, text_content: "First response", session_start: 1)

        # Create second response in different session
        expect do
          post "/polls/#{poll.id}/poll_text_responses", params: {
            poll_text_response: {
              text_content: "Second response",
              session_start: 2
            }
          }
        end.to change(PollTextResponse, :count).by(1)

        expect(response).to have_http_status(:ok)

        responses = PollTextResponse.where(user: user, poll: poll)
        expect(responses.count).to eq(2)
        expect(responses.where(session_start: 1).first.text_content).to eq("First response")
        expect(responses.where(session_start: 2).first.text_content).to eq("Second response")
      end

      it "updates the existing text response when re-submitted in the same session without reporting an error" do
        create(:poll_text_response, user: user, poll: poll, text_content: "Initial text", session_start: 1)
        allow(Rails.error).to receive(:report)

        expect do
          post "/polls/#{poll.id}/poll_text_responses", params: {
            poll_text_response: {
              text_content: "Updated text",
              session_start: 1
            }
          }
        end.not_to change(PollTextResponse, :count)

        expect(response).to have_http_status(:ok)
        expect(Rails.error).not_to have_received(:report)
        expect(PollTextResponse.find_by(user: user, poll: poll, session_start: 1).text_content).to eq("Updated text")
      end

      it "retries and updates the response without reporting an error when a concurrent insert wins the race" do
        allow(Rails.error).to receive(:report)
        raced_record = PollTextResponse.new(poll: poll, user: user, session_start: 1)

        allow(PollTextResponse).to receive(:find_or_initialize_by).and_wrap_original do |_method, **_args|
          create(:poll_text_response, user: user, poll: poll, text_content: "Concurrent text", session_start: 1)
          raced_record
        end

        post "/polls/#{poll.id}/poll_text_responses", params: {
          poll_text_response: {
            text_content: "Winning text",
            session_start: 1
          }
        }

        expect(response).to have_http_status(:ok)
        expect(Rails.error).not_to have_received(:report)
        expect(PollTextResponse.find_by(user: user, poll: poll, session_start: 1).text_content).to eq("Winning text")
      end
    end

    context "when poll belongs to a survey with resubmission not allowed" do
      before do
        survey.update!(allow_resubmission: false)
        # Create a response to complete the survey
        create(:poll_text_response, user: user, poll: poll, text_content: "First response", session_start: 1)
      end

      it "returns success but does not create a response when survey is completed (silent failure)" do
        expect do
          post "/polls/#{poll.id}/poll_text_responses", params: {
            poll_text_response: {
              text_content: "Second response",
              session_start: 2
            }
          }
        end.not_to change(PollTextResponse, :count)

        expect(response).to have_http_status(:success)
        json_response = response.parsed_body
        expect(json_response["success"]).to be true
      end
    end

    context "when poll does not belong to a survey" do
      let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
      let_it_be(:article, refind: true) do
        create(:article, user: author, with_tags: false, with_main_image: false)
      end
      let_it_be(:poll, refind: true) { create(:poll, article: article, type_of: :text_input) }

      it "creates or updates response using old behavior" do
        expect do
          post "/polls/#{poll.id}/poll_text_responses", params: {
            poll_text_response: {
              text_content: "Test response"
            }
          }
        end.to change(PollTextResponse, :count).by(1)

        expect(response).to have_http_status(:ok)

        text_response = PollTextResponse.last
        expect(text_response.user).to eq(user)
        expect(text_response.poll).to eq(poll)
        expect(text_response.text_content).to eq("Test response")
        expect(text_response.session_start).to eq(0)
      end

      it "returns success but does not create a duplicate response (silent failure)" do
        existing_response = create(:poll_text_response, user: user, poll: poll, text_content: "First response")

        post "/polls/#{poll.id}/poll_text_responses", params: {
          poll_text_response: {
            text_content: "New response"
          }
        }

        expect(response).to have_http_status(:success)
        json_response = response.parsed_body
        expect(json_response["success"]).to be true

        # Verify the original response is unchanged
        existing_response.reload
        expect(existing_response.text_content).to eq("First response")
        expect(PollTextResponse.count).to eq(1) # No new response created
      end
    end
  end
end
