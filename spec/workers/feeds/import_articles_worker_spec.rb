require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Feeds::ImportArticlesWorker, sidekiq: :inline, type: :worker do
  before_all { RequestStore.clear! }

  let_it_be(:alice) { create(:user, :without_profile, profile_image: nil, last_article_at: 1.week.ago) }
  let_it_be(:bob) { create(:user, :without_profile, profile_image: nil, last_article_at: 1.week.ago) }
  let(:worker) { subject }
  let(:feed_url) { "https://medium.com/feed/@vaidehijoshi" }

  before do
    allow(Feeds::ValidateUrl).to receive(:call).and_return(true)
  end

  include_examples "#enqueues_on_correct_queue", "medium_priority"

  describe "#perform" do
    it "processes jobs for users with feeds" do
      allow(Feeds::Import).to receive(:call)
      create(:feed_source, user: bob, feed_url: feed_url)

      # bob has a feed, and alice doesn't, so we only enqueued for bob

      Timecop.freeze(Time.current) do
        worker.perform

        expect(Feeds::Import)
          .to have_received(:call)
          .with(users_scope: User.where(id: [bob.id]), earlier_than: 4.hours.ago.iso8601)
        expect(Feeds::Import)
          .not_to have_received(:call)
          .with(users_scope: User.where(id: [alice.id]), earlier_than: 4.hours.ago.iso8601)
      end
    end

    it "enqueues job for user with the given time" do
      allow(Feeds::Import).to receive(:call)
      user = bob
      create(:feed_source, user: user, feed_url: feed_url)

      earlier_than = 1.minute.ago
      worker.perform([], earlier_than)

      expect(Feeds::Import).to have_received(:call).with(
        users_scope: User.where(id: user.id),
        earlier_than: earlier_than.iso8601,
      )
    end

    it "calls Feeds::Import with the users from the given user ids and no time" do
      user = alice

      allow(Feeds::Import).to receive(:call)

      worker.perform([user.id])

      expect(Feeds::Import).to have_received(:call).with(users_scope: User.where(id: [user.id]), earlier_than: nil)
    end

    it "skips users whose active feed sources were fetched more recently than earlier_than" do
      allow(Feeds::Import).to receive(:call)
      recent_user = alice
      create(:feed_source, user: recent_user, feed_url: feed_url, last_fetched_at: 1.hour.ago)

      due_user = bob
      create(:feed_source, user: due_user, feed_url: feed_url, last_fetched_at: 5.hours.ago)

      Timecop.freeze(Time.current) do
        worker.perform

        expect(Feeds::Import)
          .to have_received(:call)
          .with(users_scope: User.where(id: [due_user.id]), earlier_than: 4.hours.ago.iso8601)
        expect(Feeds::Import)
          .not_to have_received(:call)
          .with(users_scope: User.where(id: [recent_user.id]), earlier_than: 4.hours.ago.iso8601)
      end
    end
  end
end
