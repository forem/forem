module Articles
  # Rebuilds an article's ArticleOrganizationReference rows from its current body.
  # Unpublished articles keep no references.
  class SyncOrganizationReferencesWorker
    include Sidekiq::Job

    sidekiq_options queue: :low_priority, retry: 3, lock: :until_executing, on_conflict: :replace

    def self.sync(article, domains: nil)
      references = if article.published?
                     OrganizationReferenceExtractor.call(article, domains: domains)
                   else
                     {}
                   end
      now = Time.current
      rows = references.flat_map do |organization_id, sources|
        sources.map do |source|
          { article_id: article.id, organization_id: organization_id,
            source: ArticleOrganizationReference.sources.fetch(source), created_at: now, updated_at: now }
        end
      end

      ArticleOrganizationReference.transaction do
        ArticleOrganizationReference.where(article_id: article.id).delete_all
        ArticleOrganizationReference.insert_all(rows) if rows.any?
      end
    end

    def perform(article_id)
      article = Article.select(:id, :body_markdown, :organization_id, :published)
        .find_by(id: article_id)
      return unless article

      self.class.sync(article)
    end
  end
end
