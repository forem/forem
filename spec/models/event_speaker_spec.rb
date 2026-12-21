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

  it "enforces unique user_id per event, position bounds, and match_confidence bounds", :aggregate_failures do
    described_class.create!(event: event, user: user, display_name: "Ada", status: :suggested, match_confidence: 0.95)
    dup = described_class.new(event: event, user: user, display_name: "Ada Dup", status: :suggested)
    out_of_range = described_class.new(event: event, display_name: "Grace", match_confidence: 1.5)
    overflow_pos = described_class.new(event: event, display_name: "Grace", position: 2_147_483_648)

    expect(dup).not_to be_valid
    expect(out_of_range).not_to be_valid
    expect(overflow_pos).not_to be_valid
  end

  it "resets speaker status and clears user_id/match_confidence when the linked user is deleted",
     :aggregate_failures do
    speaker = described_class.create!(
      event: event, user: user, display_name: "Ada", status: :claimed, match_confidence: 0.99,
    )
    user.destroy!

    speaker.reload
    expect(speaker).to have_attributes(user_id: nil, display_name: "Ada", status: "unclaimed", match_confidence: nil)
    expect(speaker).to be_valid
  end

  it "rejects nil elements directly in Events::SyncSpeakers", :aggregate_failures do
    expect(Events::SyncSpeakers.call(event, [nil])).to be(false)
    expect(event.errors.full_messages.join).to include("must be an object")
  end
end
