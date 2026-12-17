module DataUpdateScripts
  # Rebuilds the organization references from the first backfill, which counted relative links,
  # email domains and organizations without posts (see Articles::OrganizationReferenceExtractor).
  class RebuildArticleOrganizationReferences
    def run
      Articles::BackfillOrganizationReferencesWorker.perform_async
    end
  end
end
