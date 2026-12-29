module Articles
  module Feeds
    module Tag
      COALESCED_PUBLISHED_SQL = "COALESCE(articles.published AND articles.published_at <= ?, false)".freeze

      def self.call(tag = nil, number_of_articles: Article::DEFAULT_FEED_PAGINATION_WINDOW_SIZE, page: 1,
                    coalesce_published: false)
        articles = tag.present? ? Article.cached_tagged_with(tag) : Article.all
        articles = coalesce_published ? articles.where(COALESCED_PUBLISHED_SQL, Time.current) : articles.published

        articles
          .limited_column_select
          .page(page)
          .per(number_of_articles)
      end
    end
  end
end
