require "rails_helper"

RSpec.describe EventSpeaker do
  let(:event) { create(:event) }
  let(:user) { create(:user) }

  it "normalizes fields and defaults to unclaimed" do
    speaker = described_class.create!(
      event: event,
      display_name: "  Aaron   Patterson ",
      role: "  Keynote ",
      source_speaker_key: " talks-db:42 ",
    )

    expect(speaker).to have_attributes(
      display_name: "Aaron Patterson",
      role: "Keynote",
      source_speaker_key: "talks-db:42",
      position: 0,
      status: "unclaimed",
    )
  end

  it "rejects suggested or claimed status without a linked user", :aggregate_failures do
    suggested = described_class.new(event: event, display_name: "Ada", status: :suggested)
    claimed = described_class.new(event: event, display_name: "Ada", status: :claimed)

    expect(suggested).not_to be_valid
    expect(claimed).not_to be_valid
  end

  it "enforces unique user_id per event and match_confidence bounds", :aggregate_failures do
    described_class.create!(event: event, user: user, display_name: "Ada", status: :suggested, match_confidence: 0.95)
    dup = described_class.new(event: event, user: user, display_name: "Ada Dup", status: :suggested)
    out_of_range = described_class.new(event: event, display_name: "Grace", match_confidence: 1.5)

    expect(dup).not_to be_valid
    expect(out_of_range).not_to be_valid
  end

  it "nullifies user_id when the linked user is deleted without dropping the speaker credit" do
    speaker = described_class.create!(event: event, user: user, display_name: "Ada", status: :claimed)
    user.destroy!

    expect(speaker.reload.user_id).to be_nil
    expect(speaker.display_name).to eq("Ada")
  end
end
