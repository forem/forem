module Organizations
  class SaveArticleWorker
    include Sidekiq::Job

    sidekiq_options queue: :high_priority

    def perform(article_id)
      Article.find_by(id: article_id)&.refresh_organization_cache!
    end
  end
end
