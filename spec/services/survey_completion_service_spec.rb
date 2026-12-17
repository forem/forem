require "rails_helper"

RSpec.describe SurveyCompletionService do
  include DatabaseLockHelpers

  self.use_transactional_tests = false

  it "serializes writes to different polls for the same respondent until the completion check finishes" do
    user = build_stubbed(:user)
    survey = build_stubbed(:survey, allow_resubmission: true)
    first = build_stubbed(:poll, survey: survey, article: nil)
    last = build_stubbed(:poll, survey: survey, article: nil)
    writer = nil

    allow(survey).to receive(:completed_by_user?) do
      writer = start_blocked_query do
        described_class.record_response(user: user, poll: last, session_start: 1, billboard_id: 2) { false }
      end
      false
    end

    described_class.record_response(user: user, poll: first, session_start: 1, billboard_id: 1) { true }
    expect(writer.value).to be_nil
  ensure
    writer&.join(10) || writer&.kill
  end
end
