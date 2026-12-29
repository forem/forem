require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe EventSpeaker do
  before_all { RequestStore.clear! }

  let_it_be(:event, refind: true) { create(:event) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }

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

  it "rejects malformed speaker rosters and non-scalar fields without clobbering existing speakers",
     :aggregate_failures do
    described_class.create!(event: event, display_name: "Existing Speaker")

    expect(Events::SyncSpeakers.call(event, [nil])).to be(false)
    expect(event.errors.full_messages.join).to include("must be an object")

    [
      [{ display_name: "Missing", user_id: 999_999 }],
      [["Ada"]],
      [[%w[display_name Ada]]],
      ["Ada"],
      [nil, { display_name: "Ada" }],
      nil,
      [{ display_name: "Ada", user_id: { id: 42 } }],
      [{ display_name: "Ada", position: [2] }],
      [{ display_name: "Ada", position: false }],
      [{ display_name: "Ada", position: 2_147_483_648 }],
      [{ display_name: "Ada", status: false }],
      [{ display_name: "Ada", status: ["claimed"] }],
      [{ display_name: "Ada", match_confidence: false }],
      [{ display_name: "Ada", match_confidence: {} }],
      [{ display_name: "Ada", role: ["Keynote"] }],
      [{ display_name: ["Ada"] }],
      [{ display_name: "Ada", source_speaker_key: {} }],
    ].each do |bad_roster|
      event.errors.clear
      expect(Events::SyncSpeakers.call(event, bad_roster)).to be(false)
      expect(event.errors).not_to be_empty
      expect(event.event_speakers.reload.pluck(:display_name)).to eq(["Existing Speaker"])
    end
  end
end
