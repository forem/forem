require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe SurveyCompletion do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:survey) { create(:survey) }
  let_it_be(:survey2) { create(:survey) }

  describe "associations" do
    it { is_expected.to belong_to(:user) }
    it { is_expected.to belong_to(:survey) }
  end

  describe "validations" do
    it { is_expected.to validate_presence_of(:completed_at) }

    it "validates uniqueness of user_id scoped to survey_id" do
      create(:survey_completion, user: user, survey: survey, completed_at: Time.current)
      duplicate = build(:survey_completion, user: user, survey: survey, completed_at: Time.current)
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:user_id]).to include("has already been taken")
    end
  end

  describe ".mark_completed!" do
    it "creates a new completion record" do
      expect do
        described_class.mark_completed!(user: user, survey: survey)
      end.to change(described_class, :count).by(1)
    end

    it "does not create duplicate completion records" do
      described_class.mark_completed!(user: user, survey: survey)

      expect do
        described_class.mark_completed!(user: user, survey: survey)
      end.not_to change(described_class, :count)
    end

    it "sets completed_at to current time" do
      completion = described_class.mark_completed!(user: user, survey: survey)
      expect(completion.completed_at).to be_within(1.second).of(Time.current)
    end

    it "uses create_or_find_by! to safely handle database race conditions" do
      allow(described_class).to receive(:create_or_find_by!).and_call_original
      described_class.mark_completed!(user: user, survey: survey)
      expect(described_class).to have_received(:create_or_find_by!).with(user: user, survey: survey)
    end
  end

  describe ".user_completed_any?" do
    it "returns true if user has completed any of the specified surveys" do
      described_class.mark_completed!(user: user, survey: survey)

      expect(described_class.user_completed_any?(user: user, survey_ids: [survey.id, survey2.id])).to be true
    end

    it "returns false if user has not completed any of the specified surveys" do
      expect(described_class.user_completed_any?(user: user, survey_ids: [survey.id, survey2.id])).to be false
    end

    it "returns false if user is blank" do
      expect(described_class.user_completed_any?(user: nil, survey_ids: [survey.id])).to be false
    end

    it "returns false if survey_ids is blank" do
      expect(described_class.user_completed_any?(user: user, survey_ids: [])).to be false
    end
  end

  describe ".completed_survey_ids_for_user" do
    it "returns survey IDs that the user has completed" do
      described_class.mark_completed!(user: user, survey: survey)
      described_class.mark_completed!(user: user, survey: survey2)

      expect(described_class.completed_survey_ids_for_user(user)).to contain_exactly(survey.id, survey2.id)
    end

    it "returns empty array if user has not completed any surveys" do
      expect(described_class.completed_survey_ids_for_user(user)).to eq([])
    end

    it "returns empty array if user is blank" do
      expect(described_class.completed_survey_ids_for_user(nil)).to eq([])
    end
  end
end
