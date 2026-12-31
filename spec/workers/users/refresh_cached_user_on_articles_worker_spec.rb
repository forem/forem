require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::RefreshCachedUserOnArticlesWorker, type: :worker do
  include_examples "#enqueues_on_correct_queue", "low_priority", 1

  it "serializes per-user execution without a finite client lock TTL while allowing follow-ups to reschedule",
     :aggregate_failures do
    options = described_class.get_sidekiq_options
    expect(options["lock"]).to eq(:until_and_while_executing)
    expect(options["lock_ttl"]).to be_nil
    expect(options["on_conflict"]).to eq(client: :log, server: :reschedule)
  end

  describe "#perform" do
    before_all { RequestStore.clear! }

    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:published_article, refind: true) do
      create(:article, user: user, published: true, with_tags: false, with_main_image: false)
    end

    let(:worker) { described_class.new }

    def create_article(**options)
      create(:article, with_tags: false, with_main_image: false, **options)
    end

    it "updates cached_user on published articles when base_subscriber is granted and busts related caches",
       :aggregate_failures do
      org = create(:organization)
      published_article.update_columns(organization_id: org.id)
      scheduled_article = create_article(user: user, published: true, published_at: 1.day.from_now)
      draft_article = create_article(user: user, published: false)
      other_article = create_article(user: other_user, published: true)

      expect(published_article.cached_user.cached_base_subscriber?).to be(false)
      expect(scheduled_article.cached_user.cached_base_subscriber?).to be(false)
      original_updated_at = published_article.reload.updated_at

      user.add_role(:base_subscriber)
      Users::BustCacheWorker.clear

      expected_ids = [published_article.id, scheduled_article.id].sort
      Timecop.travel(1.minute.from_now) do
        sidekiq_assert_enqueued_with(job: Articles::BustMultipleCachesWorker, args: [expected_ids]) do
          sidekiq_assert_enqueued_with(job: Users::BustCacheWorker, args: [user.id]) do
            sidekiq_assert_enqueued_with(job: Organizations::BustCacheWorker, args: [org.id, org.slug]) do
              worker.perform(user.id)
            end
          end
        end
      end

      published_article.reload
      expect(published_article.cached_user).to be_a(Articles::CachedEntity)
      expect(published_article.cached_user.cached_base_subscriber?).to be(true)
      expect(published_article.updated_at).to eq(original_updated_at)
      expect(scheduled_article.reload.cached_user.cached_base_subscriber?).to be(true)
      expect(draft_article.reload.cached_user.cached_base_subscriber?).to be(false)
      expect(other_article.reload.cached_user.cached_base_subscriber?).to be(false)
    end

    it "updates cached_user on published articles when base_subscriber is removed", :aggregate_failures do
      user.add_role(:base_subscriber)
      published_article.update_columns(cached_user: Articles::CachedEntity.from_object(user))
      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(true)

      user.remove_role(:base_subscriber)

      sidekiq_assert_enqueued_with(job: Articles::BustMultipleCachesWorker, args: [[published_article.id]]) do
        worker.perform(user.id)
      end

      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(false)
    end

    it "skips updates and cache busts when published articles already match the current cached_user" do
      user.add_role(:base_subscriber)
      published_article.update_columns(cached_user: Articles::CachedEntity.from_object(user))
      Users::BustCacheWorker.clear

      sidekiq_assert_no_enqueued_jobs(only: Articles::BustMultipleCachesWorker) do
        sidekiq_assert_no_enqueued_jobs(only: Users::BustCacheWorker) do
          worker.perform(user.id)
        end
      end
    end

    it "rolls back the batch update when cache-bust enqueue fails so a retry updates and purges",
       :aggregate_failures do
      user.add_role(:base_subscriber)

      allow(Articles::BustMultipleCachesWorker)
        .to receive(:perform_in)
        .and_raise(Redis::CannotConnectError, "redis unavailable")

      expect { worker.perform(user.id) }.to raise_error(Redis::CannotConnectError)
      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(false)

      allow(Articles::BustMultipleCachesWorker).to receive(:perform_in).and_call_original

      sidekiq_assert_enqueued_with(job: Articles::BustMultipleCachesWorker, args: [[published_article.id]]) do
        worker.perform(user.id)
      end

      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(true)
    end

    it "converges to the latest role state across closely spaced grant and removal refreshes",
       :aggregate_failures do
      user.add_role(:base_subscriber)
      worker.perform(user.id)
      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(true)

      user.remove_role(:base_subscriber)
      worker.perform(user.id)
      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(false)
    end

    it "re-reads and converges when the user's profile is updated mid-run", :aggregate_failures do
      stub_const("#{described_class}::BATCH_SIZE", 1)
      user.update_columns(name: "Original Name")
      second_article = create_article(user: user, published: true)
      articles = [published_article, second_article].sort_by(&:id)
      user.add_role(:base_subscriber)

      updated_mid_run = false
      allow(Articles::BustMultipleCachesWorker).to receive(:perform_in).and_wrap_original do |method, *args|
        unless updated_mid_run
          updated_mid_run = true
          Timecop.travel(1.second.from_now) do
            user.update!(name: "Updated Name")
          end
        end
        method.call(*args)
      end

      worker.perform(user.id)

      expect(articles.map { |article| article.reload.cached_user.name }).to all(eq("Updated Name"))
      expect(articles.map { |article| article.reload.cached_user.cached_base_subscriber? }).to all(be(true))
    end

    it "updates legacy published articles even when editorial validations would fail on full save" do
      published_article.update_column(:title, "")
      user.add_role(:base_subscriber)

      worker.perform(user.id)

      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(true)
    end

    it "reads committed roles from the database even if the role_names cache is stale" do
      user.add_role(:base_subscriber)
      allow(Rails.cache).to receive(:fetch).with("user-#{user.id}/role_names", anything).and_return([])

      worker.perform(user.id)

      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(true)
    end

    it "chunks updates and cache busts across batches starting with newest articles" do
      stub_const("#{described_class}::BATCH_SIZE", 2)
      extra_articles = create_list(:article, 2, user: user, published: true, with_tags: false, with_main_image: false)
      articles = [published_article, *extra_articles].sort_by(&:id)
      user.add_role(:base_subscriber)

      sidekiq_assert_enqueued_jobs(2, only: Articles::BustMultipleCachesWorker) do
        worker.perform(user.id)
      end

      enqueued_batches = Articles::BustMultipleCachesWorker.jobs.map { |job| job["args"].first }
      expect(enqueued_batches).to eq([articles.last(2).map(&:id), [articles.first.id]])
      expect(articles.map { |article| article.reload.cached_user.cached_base_subscriber? }).to all(be(true))
    end

    it "does not raise when the user does not exist" do
      expect { worker.perform(-1) }.not_to raise_error
    end
  end
end
