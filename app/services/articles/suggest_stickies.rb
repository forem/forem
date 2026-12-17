module Articles
  class SuggestStickies
    # @todo Should we make this configurable in the admin interface?
    SUGGESTION_TAGS = %w[career productivity discuss explainlikeimfive].freeze

    DEFAULT_TAG_ARTICLES_LIMIT = 3
    DEFAULT_MORE_ARTICLES_LIMIT = 7
    SELECT_COLUMNS = %i[id path title cached_tag_list cached_user organization_id user_id subforem_id].freeze

    # @api public
    #
    # A set of suggested articles related to the given :article.
    #
    # @param article [ArticleDecorator]
    # @param sample_size [Integer] How many Articles in the return set?
    #
    # @return [Array<Article>] An array Article records
    #
    # @note The resulting array of articles will be 30% articles that
    #       share tags with the given article, and 70% of articles
    #       that have tags in the SUGGESTION_TAGS constant.  These
    #       percentages are related to the DEFAULT_TAG_ARTICLES_LIMIT
    #       and DEFAULT_MORE_ARTICLES_LIMIT.
    def self.call(article, sample_size: 3)
      new(article, sample_size: sample_size).call
    end

    def initialize(article, sample_size:)
      @article = article
      # Production thresholds match the partial index_articles_on_published_at_for_suggest_stickies
      @score_num = Rails.env.production? ? 25 : -1
      @comment_score_num = Rails.env.production? ? 15 : -2
      @sample_size = sample_size
    end

    def call
      return sample_from_cached_pool unless Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

      (tag_articles + more_articles).uniq.sample(@sample_size)
    end

    private

    attr_accessor :article, :score_num, :comment_score_num

    def sample_from_cached_pool
      article_tags = article.cached_tag_list.to_s.split(", ") - ["discuss"]
      eligible = cached_candidate_pool.reject { |r| r["id"].to_i == article.id || r["user_id"].to_i == article.user_id }
      tag_pool = article_tags.empty? ? [] : eligible.select { |r| row_matches_tags?(r, article_tags) }
      more_pool = eligible.select do |r|
        r["comment_score"] && r["comment_score"].to_i > comment_score_num && row_matches_tags?(r, SUGGESTION_TAGS)
      end
      candidates = (tag_pool.sample(DEFAULT_TAG_ARTICLES_LIMIT) + more_pool.sample(DEFAULT_MORE_ARTICLES_LIMIT)).uniq
      revalidate_candidates(candidates, tag_pool + more_pool).sample(@sample_size)
    end

    def revalidate_candidates(candidates, fallback_pool)
      valid_articles = fetch_valid_articles(candidates)
      return valid_articles if valid_articles.size >= @sample_size || valid_articles.size == candidates.size

      checked_ids = candidates.to_set { |r| r["id"].to_i }
      remaining = fallback_pool.uniq { |r| r["id"] }.reject { |r| checked_ids.include?(r["id"].to_i) }
      valid_articles + fetch_valid_articles(remaining.sample(DEFAULT_TAG_ARTICLES_LIMIT + DEFAULT_MORE_ARTICLES_LIMIT))
    end

    def fetch_valid_articles(rows)
      return [] if rows.empty?

      # Re-check current subforem, ownership, and display fields since cached rows can go stale
      Article.published.from_subforem.where(archived: false, id: rows.map { |r| r["id"].to_i })
        .not_authored_by(article.user_id).select(*SELECT_COLUMNS).to_a
    end

    def cached_candidate_pool
      MemoryFirstCache.fetch(pool_cache_key, memory_expires_in: 5.minutes, redis_expires_in: 10.minutes) do
        relation = Article.published.from_subforem.where(archived: false)
          .where("score > ? OR comment_score > ?", score_num, comment_score_num)
          .where("published_at > ?", 5.days.ago).select(:id, :user_id, :cached_tag_list, :comment_score)
        Article.connection.select_all(relation.to_sql).to_a
      end
    end

    def pool_cache_key
      keys = %i[subforem_id root_subforem_id default_subforem_id]
      scope = Subforem.disabled_by_env? ? "all" : RequestStore.store.values_at(*keys).join(":")
      "suggest_stickies_pool/v1/#{scope}/#{score_num}/#{comment_score_num}"
    end

    def row_matches_tags?(row, tags)
      row["cached_tag_list"].to_s.split(",").any? { |tag| tags.include?(tag.strip) }
    end

    def tag_articles
      article_tags = article.cached_tag_list.to_s.split(", ") - ["discuss"]
      return [] if article_tags.empty?

      scope = Article
        .where("score > ? OR comment_score > ?", score_num, comment_score_num)
        .limit(DEFAULT_TAG_ARTICLES_LIMIT)

      apply_common_scope(scope: scope, tags: article_tags)
    end

    # @note This previously used a `.limit(10 - tag_articles.count)`,
    #       which meant we were running an unnecessary count query.
    #       We also had a guard clause that said if we have more than
    #       6 tag_articles, we should return an empty array.  However,
    #       with the initial limit of 3 for tag articles, that guard
    #       was unnecessary.
    def more_articles
      scope = Article
        .where("comment_score > ?", comment_score_num)
        .limit(DEFAULT_MORE_ARTICLES_LIMIT)

      apply_common_scope(scope: scope, tags: SUGGESTION_TAGS)
    end

    # A helper method to ensure a consistent lookup
    def apply_common_scope(scope:, tags:)
      # Columns needed for _sticky_nav (includes cached_user for avatar)
      scope.published.from_subforem
        .where(archived: false)
        .cached_tagged_with_any(tags)
        .unscope(:select)
        .select(*SELECT_COLUMNS)
        .where.not(id: article.id)
        .not_authored_by(article.user_id)
        .where("published_at > ?", 5.days.ago)
        .order(Arel.sql("RANDOM()"))
    end
  end
end
