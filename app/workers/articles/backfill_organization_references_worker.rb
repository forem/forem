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
      articles = scope.select(:id, :body_markdown, :organization_id, :published)
        .order(id: :desc).limit(BATCH_SIZE).to_a
      return if articles.empty?

      domains = [Settings::General.app_domain, *Subforem.cached_domains].compact_blank.uniq
      articles.each { |article| SyncOrganizationReferencesWorker.sync(article, domains: domains) }

      self.class.perform_async(articles.last.id, window_days) if articles.size == BATCH_SIZE
    end
  end
end
