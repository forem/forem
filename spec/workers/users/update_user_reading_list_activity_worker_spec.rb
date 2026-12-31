require "rails_helper"

RSpec.describe Users::UpdateUserReadingListActivityWorker, type: :worker do
  let(:user) { build_stubbed(:user, :without_profile, profile_image: nil) }

  describe "#perform" do
    before do
      allow(UserActivity).to receive(:update_reading_list_articles_for)
    end

    it "calls UserActivity.update_reading_list_articles_for with user_id" do
      described_class.new.perform(user.id)
      expect(UserActivity).to have_received(:update_reading_list_articles_for).with(user.id)
    end

    it "returns early if user_id is nil" do
      described_class.new.perform(nil)
      expect(UserActivity).not_to have_received(:update_reading_list_articles_for)
    end
  end
end
