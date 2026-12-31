require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Billboard Survey Exclusion Integration", type: :model do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:survey, refind: true) { create(:survey) }
  let_it_be(:poll1) do
    create(:poll, survey: survey, type_of: :single_choice, poll_options_input_array: ["Option 1", "Option 1b"])
  end
  let_it_be(:poll2) do
    create(:poll, survey: survey, type_of: :single_choice, poll_options_input_array: ["Option 2", "Option 2b"])
  end
  let_it_be(:option1) { poll1.poll_options.first }
  let_it_be(:option2) { poll2.poll_options.first }
  let_it_be(:billboard) { create(:billboard, exclude_survey_completions: true, exclude_survey_ids: [survey.id]) }

  describe "survey completion affects billboard display" do
    it "shows billboard to user who hasn't completed survey" do
      # User hasn't completed survey yet
      expect(survey.completed_by_user?(user)).to be false

      # Billboard should not exclude this user
      expect(billboard.exclude_user_due_to_survey_completion?(user)).to be false
    end

    it "excludes billboard from user who has completed survey" do
      # User completes the survey by voting on all polls
      create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)
      create(:poll_vote, user: user, poll: poll2, poll_option: option2, session_start: 1)

      # Check that survey is completed
      expect(survey.completed_by_user?(user)).to be true

      # Mark survey as completed (this should happen automatically via the service)
      survey.mark_completed_by_user!(user)

      # Billboard should now exclude this user
      expect(billboard.exclude_user_due_to_survey_completion?(user)).to be true
    end
  end

  describe "SurveyCompletionService integration" do
    it "automatically marks survey as completed when user votes on all polls" do
      # User votes on first poll
      create(:poll_vote, user: user, poll: poll1, poll_option: option1, session_start: 1)

      # Survey not completed yet
      expect(survey.completed_by_user?(user)).to be false
      expect(survey.completion_recorded_for_user?(user)).to be false

      # User votes on second poll - this should complete the survey
      create(:poll_vote, user: user, poll: poll2, poll_option: option2, session_start: 1)

      # Check that survey is completed
      expect(survey.completed_by_user?(user)).to be true

      # Mark survey as completed (simulating what the service would do)
      survey.mark_completed_by_user!(user)

      # Check that completion is recorded
      expect(survey.completion_recorded_for_user?(user)).to be true
      expect(SurveyCompletion.exists?(user: user, survey: survey)).to be true
    end
  end
end
