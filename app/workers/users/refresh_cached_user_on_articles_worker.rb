module Users
  # Refreshes `articles.cached_user` in place for a user's published articles without
  # running full ActiveRecord validations/callbacks or blocking `Users::ResaveArticlesWorker`.
  class RefreshCachedUserOnArticlesWorker
    include Sidekiq::Job
    include Sidekiq::Throttled::Job

    BATCH_SIZE = 100
    MAX_PASSES = 3

    sidekiq_throttle(concurrency: { limit: 2 })
    # Serialize per-user refreshes with `until_and_while_executing` (without a finite
    # `lock_ttl`, which in sidekiq-unique-jobs 7.x expires the client lock and causes
    # queued jobs to drop silently when unlock fails) so overlapping grant/remove jobs
    # cannot write an older snapshot last while mid-run changes still queue and reschedule.
    sidekiq_options queue: :low_priority,
                    retry: 5,
                    lock: :until_and_while_executing,
                    on_conflict: { client: :log, server: :reschedule }

    def perform(user_id)
      delay = BustCacheBaseWorker::AFTER_COMMIT_DELAY

      MAX_PASSES.times do |pass|
        user = User.includes(:roles).find_by(id: user_id)
        break unless user

        initial_updated_at = user.updated_at
        refresh_published_articles(user, delay)

        current_updated_at = User.where(id: user.id).pick(:updated_at)
        break if current_updated_at.nil? || current_updated_at == initial_updated_at

        self.class.perform_in(delay, user.id) if pass == MAX_PASSES - 1
      end
    end

    private

    def refresh_published_articles(user, delay)
      cached_user = Articles::CachedEntity.from_object(user)
      serialized_cached_user = Article.type_for_attribute("cached_user").serialize(cached_user)

      user.articles.where(published: true).in_batches(of: BATCH_SIZE, order: :desc) do |batch|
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
