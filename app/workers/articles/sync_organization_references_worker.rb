module Articles
  # Rebuilds an article's ArticleOrganizationReference rows from its current body.
  # Unpublished articles keep no references.
  class SyncOrganizationReferencesWorker
    include Sidekiq::Job

    sidekiq_options queue: :low_priority, retry: 3, lock: :until_executing, on_conflict: :replace

    LOCK_NAMESPACE = 9_173_041
    COLUMNS = %i[id body_markdown organization_id published].freeze

    # Reads the article inside the write transaction, under a per-article advisory lock, so a
    # slower sync (such as a backfill batch) can never store references from an older revision.
    def self.sync(article_id, domains: nil)
      ArticleOrganizationReference.transaction do
        ArticleOrganizationReference.connection.execute(
          ArticleOrganizationReference.sanitize_sql(["SELECT pg_advisory_xact_lock(?, ?)", LOCK_NAMESPACE, article_id]),
        )
        article = Article.select(*COLUMNS).find_by(id: article_id)
        references = article&.published? ? OrganizationReferenceExtractor.call(article, domains: domains) : {}
        replace_references(article_id, references)
      end
    end

    def self.replace_references(article_id, references)
      now = Time.current
      rows = references.flat_map do |organization_id, sources|
        sources.map do |source|
          { article_id: article_id, organization_id: organization_id,
            source: ArticleOrganizationReference.sources.fetch(source), created_at: now, updated_at: now }
        end
      end

      ArticleOrganizationReference.where(article_id: article_id).delete_all
      ArticleOrganizationReference.insert_all(rows) if rows.any?
    end
    private_class_method :replace_references

    def perform(article_id)
      self.class.sync(article_id)
    end
  end
end
