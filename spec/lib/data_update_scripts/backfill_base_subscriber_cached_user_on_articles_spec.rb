require "rails_helper"
require Rails.root.join("lib/data_update_scripts/20261231174500_backfill_base_subscriber_cached_user_on_articles.rb")

RSpec.describe DataUpdateScripts::BackfillBaseSubscriberCachedUserOnArticles do
  describe "#run" do
    it "enqueues refreshes only for base_subscriber users with stale published articles", :aggregate_failures do
      stale_subscriber = create(:user)
      create(:article, user: stale_subscriber, published: true)
      stale_subscriber.add_role(:base_subscriber)

      scheduled_subscriber = create(:user)
      create(:article, user: scheduled_subscriber, published: true, published_at: 1.day.from_now)
      scheduled_subscriber.add_role(:base_subscriber)

      fresh_subscriber = create(:user)
      fresh_subscriber.add_role(:base_subscriber)
      create(:article, user: fresh_subscriber, published: true)

      draft_only_subscriber = create(:user)
      create(:article, user: draft_only_subscriber, published: false)
      draft_only_subscriber.add_role(:base_subscriber)

      regular_user = create(:user)
      create(:article, user: regular_user, published: true)

      Users::RefreshCachedUserOnArticlesWorker.clear

      sidekiq_assert_enqueued_with(job: Users::RefreshCachedUserOnArticlesWorker, args: [stale_subscriber.id]) do
        sidekiq_assert_enqueued_with(job: Users::RefreshCachedUserOnArticlesWorker, args: [scheduled_subscriber.id]) do
          described_class.new.run
        end
      end

      enqueued_user_ids = Users::RefreshCachedUserOnArticlesWorker.jobs.map { |job| job["args"].first }
      expect(enqueued_user_ids).to contain_exactly(stale_subscriber.id, scheduled_subscriber.id)
    end

    it "is a no-op when the base_subscriber role does not exist" do
      Role.where(name: "base_subscriber").delete_all

      sidekiq_assert_no_enqueued_jobs(only: Users::RefreshCachedUserOnArticlesWorker) do
        described_class.new.run
      end
    end
  end
end
