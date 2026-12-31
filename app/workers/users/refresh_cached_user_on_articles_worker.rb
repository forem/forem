module Users
  # Refreshes `articles.cached_user` in place for a user's published articles without
  # running full ActiveRecord validations/callbacks or blocking `Users::ResaveArticlesWorker`.
  class RefreshCachedUserOnArticlesWorker
    include Sidekiq::Job
    include Sidekiq::Throttled::Job

    BATCH_SIZE = 100

    sidekiq_throttle(concurrency: { limit: 2 })
    # Serialize per-user refreshes with `until_and_while_executing` so overlapping
    # grant/remove jobs cannot write an older snapshot last, while still allowing a
    # role change made mid-run to queue and reschedule a follow-up refresh.
    sidekiq_options queue: :low_priority,
                    retry: 5,
                    lock: :until_and_while_executing,
                    lock_ttl: 600,
                    on_conflict: { client: :log, server: :reschedule }

    def perform(user_id)
      user = User.includes(:roles).find_by(id: user_id)
      return unless user

      cached_user = Articles::CachedEntity.from_object(user)
      serialized_cached_user = Article.type_for_attribute("cached_user").serialize(cached_user)
      delay = BustCacheBaseWorker::AFTER_COMMIT_DELAY

      user.articles.published.in_batches(of: BATCH_SIZE) do |batch|
        stale_rows = batch.where("cached_user IS DISTINCT FROM ?", serialized_cached_user)
          .order(:id)
          .pluck(:id, :organization_id)
        next if stale_rows.empty?

        stale_ids = stale_rows.map(&:first)
        org_ids = stale_rows.filter_map(&:last).uniq
        orgs = org_ids.any? ? Organization.where(id: org_ids).pluck(:id, :slug) : []

        # Push busts inside the transaction so a Redis enqueue error rolls back the
        # batch and lets Sidekiq retry both the DB write and cache purges; the delay
        # keeps purges from running before the transaction commits.
        Article.transaction do
          Article.where(id: stale_ids).update_all(cached_user: cached_user)
          Articles::BustMultipleCachesWorker.perform_in(delay, stale_ids)
          Users::BustCacheWorker.perform_in(delay, user.id)
          orgs.each do |org_id, slug|
            Organizations::BustCacheWorker.perform_in(delay, org_id, slug)
          end
        end
      end
    end
  end
end
