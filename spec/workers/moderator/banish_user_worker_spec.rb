require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Moderator::BanishUserWorker, type: :worker do
  include_examples "#enqueues_on_correct_queue", "high_priority", 1

  describe "#perform" do
    let_it_be(:user, refind: true) do
      RequestStore.clear!
      create(:user, profile_image: nil)
    end
    let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }

    it "banishes the user, deletes content, clears profile fields, and records who banished them",
       :aggregate_failures do
      profile_field = create(:profile_field, label: "Test field")
      attr_name = profile_field.attribute_name
      user.profile.update!(attr_name => "text is here")
      create(:article, user: user, with_tags: false, with_main_image: false)
      user.follow(user2)

      described_class.new.perform(admin.id, user.id)
      user.reload

      expect(user.username).to include("spam")
      expect(user.suspended?).to be(true)
      expect(user.reactions.count).to eq(0)
      expect(user.comments.count).to eq(0)
      expect(user.articles.count).to eq(0)
      expect(user.follows.count).to eq(0)
      expect(user.profile.public_send(attr_name)).to be_blank
      expect(BanishedUser.count).to eq(1)
      expect(BanishedUser.last.banished_by).to eq(admin)
    end

    it "reports errors and increments failure telemetry when banishing fails", :aggregate_failures do
      error = StandardError.new("banish failure")
      allow(Moderator::BanishUser).to receive(:call).and_raise(error)
      allow(ForemStatsClient).to receive(:count)
      allow(Rails.error).to receive(:report)

      described_class.new.perform(admin.id, user.id)

      expect(ForemStatsClient).to have_received(:count)
        .with("moderators.banishuser", 1, tags: ["action:failed", "user_id:#{user.id}"])
      expect(Rails.error).to have_received(:report).with(error)
    end
  end
end
