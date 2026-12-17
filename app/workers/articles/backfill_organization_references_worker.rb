module Articles
  # Walks published articles newest-first in bounded batches, rebuilding their organization
  # references, then enqueues itself for the next batch. Safe to run again.
  class BackfillOrganizationReferencesWorker
    include Sidekiq::Job

    sidekiq_options queue: :low_priority, retry: 3, lock: :until_executing

    BATCH_SIZE = 500
    DEFAULT_WINDOW_DAYS = 180

    def perform(before_id = nil, window_days = DEFAULT_WINDOW_DAYS)
      scope = Article.published.where(published_at: window_days.to_i.days.ago..Time.current)
      scope = scope.where(id: ...before_id) if before_id
      article_ids = scope.order(id: :desc).limit(BATCH_SIZE).ids
      return if article_ids.empty?

      domains = OrganizationReferenceExtractor.default_domains
      verified_org_names = OrganizationReferenceExtractor.verified_org_names
      article_ids.each do |article_id|
        SyncOrganizationReferencesWorker.sync(article_id, domains: domains, verified_org_names: verified_org_names)
      end

      self.class.perform_async(article_ids.last, window_days) if article_ids.size == BATCH_SIZE
    end
  end
end
