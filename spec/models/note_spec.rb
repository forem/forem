require "rails_helper"

RSpec.describe Note do
  it { is_expected.to belong_to(:noteable) }
  it { is_expected.to belong_to(:author).class_name("User").optional }

  it { is_expected.to validate_presence_of(:content) }
  it { is_expected.to validate_presence_of(:reason) }

  describe ".find_for_reports" do
    it "returns only FeedbackMessage notes when another noteable shares the same id" do
      user = create(:user)
      feedback_message = create(:feedback_message, id: user.id)
      report_note = create(:note, noteable: feedback_message, author: user)
      create(:note, noteable: user, author: user)

      expect(described_class.find_for_reports([feedback_message.id])).to eq([report_note])
    end

    it "returns an empty relation when feedback_message_ids is blank" do
      expect(described_class.find_for_reports([])).to be_empty
    end
  end
end
