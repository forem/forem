module Users
  # Refreshes `articles.cached_user` in place for a user's published articles without
  # running full ActiveRecord validations/callbacks or blocking `Users::ResaveArticlesWorker`.
  class RefreshCachedUserOnArticlesWorker
    include Sidekiq::Job
    include Sidekiq::Throttled::Job

    BATCH_SIZE = 100

    sidekiq_throttle(concurrency: { limit: 2 })
    sidekiq_options queue: :low_priority, retry: 5, lock: :until_executing, on_conflict: :replace

    def perform(user_id)
      user = User.includes(:roles).find_by(id: user_id)
      return unless user

      cached_user = Articles::CachedEntity.from_object(user)
      serialized_cached_user = Article.type_for_attribute("cached_user").serialize(cached_user)

      user.articles.published.in_batches(of: BATCH_SIZE) do |batch|
        stale_ids = batch.where("cached_user IS DISTINCT FROM ?", serialized_cached_user).ids
        next if stale_ids.empty?

        Article.where(id: stale_ids).update_all(cached_user: cached_user)
        Articles::BustMultipleCachesWorker.perform_async(stale_ids)
      end
    end
  end
end
