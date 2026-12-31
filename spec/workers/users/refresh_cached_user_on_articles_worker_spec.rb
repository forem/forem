require "rails_helper"

RSpec.describe Users::RefreshCachedUserOnArticlesWorker, type: :worker do
  include_examples "#enqueues_on_correct_queue", "low_priority", 1

  describe "#perform" do
    let(:worker) { described_class.new }

    it "updates cached_user on published articles when base_subscriber is granted and busts their caches",
       :aggregate_failures do
      user = create(:user)
      published_article = create(:article, user: user, published: true)
      draft_article = create(:article, user: user, published: false)
      other_article = create(:article, published: true)

      expect(published_article.cached_user.cached_base_subscriber?).to be(false)
      original_updated_at = published_article.reload.updated_at

      user.add_role(:base_subscriber)

      Timecop.travel(1.minute.from_now) do
        sidekiq_assert_enqueued_with(job: Articles::BustMultipleCachesWorker, args: [[published_article.id]]) do
          worker.perform(user.id)
        end
      end

      published_article.reload
      expect(published_article.cached_user).to be_a(Articles::CachedEntity)
      expect(published_article.cached_user.cached_base_subscriber?).to be(true)
      expect(published_article.updated_at).to eq(original_updated_at)
      expect(draft_article.reload.cached_user.cached_base_subscriber?).to be(false)
      expect(other_article.reload.cached_user.cached_base_subscriber?).to be(false)
    end

    it "updates cached_user on published articles when base_subscriber is removed", :aggregate_failures do
      user = create(:user)
      user.add_role(:base_subscriber)
      published_article = create(:article, user: user, published: true)
      expect(published_article.cached_user.cached_base_subscriber?).to be(true)

      user.remove_role(:base_subscriber)

      sidekiq_assert_enqueued_with(job: Articles::BustMultipleCachesWorker, args: [[published_article.id]]) do
        worker.perform(user.id)
      end

      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(false)
    end

    it "skips updates and cache busts when published articles already match the current cached_user" do
      user = create(:user)
      user.add_role(:base_subscriber)
      create(:article, user: user, published: true)

      sidekiq_assert_no_enqueued_jobs(only: Articles::BustMultipleCachesWorker) do
        worker.perform(user.id)
      end
    end

    it "updates legacy published articles even when editorial validations would fail on full save" do
      user = create(:user)
      published_article = create(:article, user: user, published: true)
      published_article.update_column(:title, "")
      user.add_role(:base_subscriber)

      worker.perform(user.id)

      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(true)
    end

    it "reads committed roles from the database even if the role_names cache is stale" do
      user = create(:user)
      published_article = create(:article, user: user, published: true)
      user.add_role(:base_subscriber)
      allow(Rails.cache).to receive(:fetch).with("user-#{user.id}/role_names", anything).and_return([])

      worker.perform(user.id)

      expect(published_article.reload.cached_user.cached_base_subscriber?).to be(true)
    end

    it "chunks updates and cache busts across batches" do
      stub_const("#{described_class}::BATCH_SIZE", 2)
      user = create(:user)
      articles = create_list(:article, 3, user: user, published: true).sort_by(&:id)
      user.add_role(:base_subscriber)

      sidekiq_assert_enqueued_jobs(2, only: Articles::BustMultipleCachesWorker) do
        worker.perform(user.id)
      end

      enqueued_batches = Articles::BustMultipleCachesWorker.jobs.map { |job| job["args"].first }
      expect(enqueued_batches).to eq([articles.first(2).map(&:id), [articles.last.id]])
      expect(articles.map { |article| article.reload.cached_user.cached_base_subscriber? }).to all(be(true))
    end

    it "does not raise when the user does not exist" do
      expect { worker.perform(-1) }.not_to raise_error
    end
  end
end
