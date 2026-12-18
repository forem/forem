module DataUpdateScripts
  # Rebuilds the organization references from the first backfill, which counted relative links,
  # email domains and organizations without posts (see Articles::OrganizationReferenceExtractor).
  class RebuildArticleOrganizationReferences
    BATCH_SIZE = 500

    def run
      Articles::BackfillOrganizationReferencesWorker.perform_async
      last_id = 0
      loop do
        ids = ArticleOrganizationReference.where("article_id > ?", last_id)
          .distinct.order(:article_id).limit(BATCH_SIZE).pluck(:article_id)
        break if ids.empty?

        Articles::SyncOrganizationReferencesWorker.perform_bulk(ids.map { |id| [id] })
        last_id = ids.last
      end
    end
  end
end
