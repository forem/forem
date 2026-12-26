require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Spam::ReactionRingDetectionWorker, type: :worker do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:articles) do
    Array.new(5) do
      create(:article, user: author, published: true, with_tags: false, with_main_image: false)
    end
  end

  before_all do
    articles.each do |article|
      create(:reaction, user: user, reactable: article, category: "like", created_at: 2.months.ago)
    end
  end

  before do
    stub_const("Spam::ReactionRingDetector::MIN_REACTIONS_THRESHOLD", 5)
    allow(Spam::ReactionRingDetector).to receive(:new).and_call_original
  end

  describe "#perform" do
    context "when user does not exist" do
      it "returns early" do
        described_class.new.perform(999_999)
        expect(Spam::ReactionRingDetector).not_to have_received(:new)
      end
    end

    context "when user has insufficient reactions" do
      before { user.reactions.last.destroy! }

      it "returns early without running detection" do
        described_class.new.perform(user.id)
        expect(Spam::ReactionRingDetector).not_to have_received(:new)
      end
    end

    context "when user is admin" do
      before { user.add_role(:admin) }

      it "returns early without running detection" do
        described_class.new.perform(user.id)
        expect(Spam::ReactionRingDetector).not_to have_received(:new)
      end
    end

    context "when user is trusted" do
      before { user.add_role(:trusted) }

      it "returns early without running detection" do
        described_class.new.perform(user.id)
        expect(Spam::ReactionRingDetector).not_to have_received(:new)
      end
    end

    context "when user meets criteria for analysis" do
      before { allow(Rails.logger).to receive(:info) }

      it "runs detection and logs when a ring is detected", :aggregate_failures do
        detector = instance_double(Spam::ReactionRingDetector, call: true)
        allow(Spam::ReactionRingDetector).to receive(:new).with(user.id).and_return(detector)

        described_class.new.perform(user.id)

        expect(Spam::ReactionRingDetector).to have_received(:new).with(user.id)
        expect(detector).to have_received(:call)
        expect(Rails.logger).to have_received(:info).with("Reaction ring detected for user #{user.id}")
        expect(Rails.logger).to have_received(:info)
          .with("Reaction ring detected for user #{user.id} - moderators should be notified")
      end

      it "runs detection and does not log when no ring is detected", :aggregate_failures do
        detector = instance_double(Spam::ReactionRingDetector, call: false)
        allow(Spam::ReactionRingDetector).to receive(:new).with(user.id).and_return(detector)

        described_class.new.perform(user.id)

        expect(Spam::ReactionRingDetector).to have_received(:new).with(user.id)
        expect(detector).to have_received(:call)
        expect(Rails.logger).not_to have_received(:info).with("Reaction ring detected for user #{user.id}")
      end
    end
  end
end
