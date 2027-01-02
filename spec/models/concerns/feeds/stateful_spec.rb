require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Feeds::Stateful do
  before_all { RequestStore.clear! }

  # Test via Feeds::ImportLog which includes the concern
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  describe "valid transitions" do
    it "allows pending → fetching" do
      log = build_stubbed(:feed_import_log, user: user, status: :pending)
      log.status = :fetching
      expect(log).to be_valid
    end

    it "allows fetching → parsing" do
      log = build_stubbed(:feed_import_log, user: user, status: :fetching)
      log.status = :parsing
      expect(log).to be_valid
    end

    it "allows parsing → importing" do
      log = build_stubbed(:feed_import_log, user: user, status: :parsing)
      log.status = :importing
      expect(log).to be_valid
    end

    it "allows importing → completed" do
      log = build_stubbed(:feed_import_log, user: user, status: :importing)
      log.status = :completed
      expect(log).to be_valid
    end

    it "allows any state → failed" do
      %i[pending fetching parsing importing].each do |initial_status|
        log = build_stubbed(:feed_import_log, user: user, status: initial_status)
        log.status = :failed
        expect(log).to be_valid, "Expected #{initial_status} → failed to be valid"
      end
    end
  end

  describe "invalid transitions" do
    it "rejects pending → completed" do
      log = build_stubbed(:feed_import_log, user: user, status: :pending)
      log.status = :completed
      expect(log).not_to be_valid
      expect(log.errors[:status].first).to include("cannot transition from pending to completed")
    end

    it "rejects pending → importing" do
      log = build_stubbed(:feed_import_log, user: user, status: :pending)
      log.status = :importing
      expect(log).not_to be_valid
    end

    it "rejects completed → anything" do
      log = build_stubbed(:feed_import_log, user: user, status: :completed)
      log.status = :failed
      expect(log).not_to be_valid
    end

    it "rejects failed → anything" do
      log = build_stubbed(:feed_import_log, user: user, status: :failed, error_message: "test")
      log.status = :pending
      expect(log).not_to be_valid
    end

    it "rejects fetching → completed (skipping steps)" do
      log = build_stubbed(:feed_import_log, user: user, status: :fetching)
      log.status = :completed
      expect(log).not_to be_valid
    end
  end

  describe "#transition_to!" do
    let_it_be(:pending_log, refind: true) { create(:feed_import_log, user: user, status: :pending) }

    it "transitions to a valid state" do
      pending_log.transition_to!(:fetching)
      expect(pending_log.reload).to be_fetching
    end

    it "raises on invalid transition" do
      expect { pending_log.transition_to!(:completed) }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end

  describe "new records" do
    it "allows creating a record with any status" do
      log = build(:feed_import_log, user: user, status: :completed)
      expect(log).to be_valid
    end
  end
end
