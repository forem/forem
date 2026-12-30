require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "PollSkips" do
  before_all { RequestStore.clear! }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:poll, refind: true) { create(:poll, article: nil) }

  before { sign_in user }

  describe "POST /poll_skips" do
    it "votes on behalf of current user" do
      post "/poll_skips", params: { poll_skip: { poll_id: poll.id } }

      json = response.parsed_body

      expect(json["voting_data"]["votes_count"]).to eq(0)
      expect(json["voting_data"]["votes_distribution"]).to include([poll.poll_options.first.id, 0])
      expect(json["poll_id"]).to eq(poll.id)
      expect(json["voted"]).to be(false)
      expect(user.poll_skips.size).to eq(1)
    end

    it "does not allow two skips" do
      expect do
        post "/poll_skips", params: { poll_skip: { poll_id: poll.id } }
        post "/poll_skips", params: { poll_skip: { poll_id: poll.id } }
      end.to change(user.poll_skips, :count).by(1)
    end

    it "does not raise or report an error when skipping a survey poll twice in the same session" do
      survey = create(:survey)
      survey_poll = create(:poll, survey: survey)
      allow(Rails.error).to receive(:report)

      expect do
        post "/poll_skips", params: { poll_skip: { poll_id: survey_poll.id, session_start: 1 } }
        post "/poll_skips", params: { poll_skip: { poll_id: survey_poll.id, session_start: 1 } }
      end.to change(user.poll_skips, :count).by(1)

      expect(Rails.error).not_to have_received(:report)
    end

    it "allows skipping a survey poll again in a new resubmission session without RecordNotUnique" do
      survey = create(:survey, allow_resubmission: true)
      survey_poll = create(:poll, survey: survey)
      allow(Rails.error).to receive(:report)

      post "/poll_skips", params: { poll_skip: { poll_id: survey_poll.id, session_start: 1 } }
      post "/poll_skips", params: { poll_skip: { poll_id: survey_poll.id, session_start: 2 } }

      expect(Rails.error).not_to have_received(:report)
      expect(user.poll_skips.find_by(poll_id: survey_poll.id).session_start).to eq(2)
    end
  end
end
