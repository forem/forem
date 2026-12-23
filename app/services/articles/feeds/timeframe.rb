module Articles
  module Feeds
    module Timeframe
      def self.call(timeframe, tag: nil, minimum_score: -20,
                    number_of_articles: Article::DEFAULT_FEED_PAGINATION_WINDOW_SIZE, page: 1)
        articles = ::Articles::Feeds::Tag.call(tag)

        articles = articles.published.from_subforem
        articles = articles.where("published_at > ?", ::Timeframe.datetime(timeframe)) if timeframe != "infinity"
        articles
          .where("score > ?", minimum_score)
          .order(score: :desc, id: :desc)
          .page(page)
          .per(number_of_articles)
      end
    end
  end
end
