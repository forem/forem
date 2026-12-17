module DataUpdateScripts
  # Builds organization references for recently published articles, which are saved before
  # Articles::SyncOrganizationReferencesWorker existed. The worker walks the articles in
  # bounded batches, one job at a time.
  class BackfillArticleOrganizationReferences
    def run
      Articles::BackfillOrganizationReferencesWorker.perform_async
    end
  end
end
