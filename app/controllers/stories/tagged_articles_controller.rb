module Stories
  class TaggedArticlesController < ApplicationController
    before_action :set_cache_control_headers, only: :index

    SIGNED_OUT_RECORD_COUNT = 15
    MAX_PAGE = 100

    rescue_from ArgumentError, with: :bad_request

    def index
      @tag = Tag.find_by(name: params[:tag].downcase) || not_found

      if @tag.alias_for.present?
        set_surrogate_key_header @tag.record_key, tag_feed_surrogate_key
        redirect_permanently_to("/t/#{@tag.alias_for}")
        return
      end

      @page = page_number_param
      not_found if @page < 1 || @page > MAX_PAGE

      set_number_of_articles(tag: @tag)

      set_stories(number_of_articles: @number_of_articles, tag: @tag, page: @page)

      if agent_page_request?
        return render_agent_page(
          AgentPages::Builders::TagBuilder.build(
            tag: @tag,
            stories: @stories,
            page: @page,
            timeframe: params[:timeframe],
            canonical_url: canonical_agent_url,
            markdown_links: agent_page_context.mode == :reader,
          ),
        )
      end

      set_surrogate_key_header @stories.map(&:record_key), @tag.record_key, tag_feed_surrogate_key
      set_cache_control_headers(86_400,
                                stale_while_revalidate: 1000,
                                stale_if_error: 86_400)
    end

    private

    def tag_feed_surrogate_key
      if Timeframe::FILTER_TIMEFRAMES.include?(params[:timeframe])
        "tag-#{@tag.name}-top-#{params[:timeframe]}"
      elsif params[:timeframe] == Timeframe::LATEST_TIMEFRAME
        "tag-#{@tag.name}-latest"
      else
        "tag-#{@tag.name}-home"
      end
    end

    def set_number_of_articles(tag:)
      @number_of_articles = user_signed_in? && !agent_page_request? ? 5 : SIGNED_OUT_RECORD_COUNT
      # stories/tagged_articles/_sidebar only renders pagination (which reads
      # @num_published_articles) for signed-out requests on supported tags.
      return if user_signed_in? || !tag.supported?

      @num_published_articles = if tag.requires_approval?
                                  tag.articles.published.from_subforem.approved
                                    .limit(max_paginated_articles).count
                                else
                                  Rails.cache.fetch("#{tag.cache_key}/article-cached-tagged-count",
                                                    expires_in: 72.hours) do
                                    tagged_count(tag: tag)
                                  end
                                end
    end

    # @raise [ActiveRecord::NotFound] if we don't have an "established" tag
    def set_stories(number_of_articles:, page:, tag:)
      stories = Articles::Feeds::Tag.call(
        tag.name,
        number_of_articles: number_of_articles,
        page: page,
        coalesce_published: unbounded_hotness_feed?(tag: tag),
      )

      stories = stories.approved if tag.requires_approval?

      # Now, apply the filter.
      stories = stories_by_timeframe(stories: stories)
      stories = stories.full_posts.from_subforem
      # Full-post feed cards never read processed_html (only status previews do),
      # so skip hydrating that heavy column for every story on the page.
      stories = stories.reselect(*(stories.select_values - [:processed_html, Article::STATUS_PROCESSED_HTML_SELECT]))
      # Signed-out and agent renders go through URL.article, which reads each org story's
      # organization (custom domain check); batch those into one query.
      stories = stories.preload(:organization) if !user_signed_in? || agent_page_request?
      @stories = stories.decorate

      # NOTE: We want to check if there are any stories regardless of timeframe. Any story on
      # this page is one of those (same tag, approval, subforem and page offset, narrower
      # filters), so the separate existence query only runs when the page came back empty.
      not_found if @stories.empty? && !established?(tag: tag, offset: stories.offset_value)

      # articles/_single_story calls `story.context_notes.first` and reads
      # public_reaction_categories for every story with reactions; batch-preload
      # both in single round-trips instead of one query/cache.get per story.
      ActiveRecord::Associations::Preloader.new(
        records: @stories.map(&:object), associations: :context_notes, scope: ContextNote.order(:id),
      ).call
      Article.preload_reaction_counts_for_reactable(
        @stories.map(&:object).select { |story| story.public_reactions_count.positive? },
      )
    end

    # Sidebar pagination clamps `(@num_published_articles.to_f / @number_of_articles).ceil`
    # to `MAX_PAGE`, so cap the count subquery at that ceiling instead of scanning every
    # historical tagging on high-volume tags.
    def tagged_count(tag:)
      tag.articles.published.from_subforem
        .where(score: Settings::UserExperience.tag_feed_minimum_score..)
        .limit(max_paginated_articles)
        .count
    end

    def max_paginated_articles
      (@number_of_articles || SIGNED_OUT_RECORD_COUNT) * MAX_PAGE
    end

    # Do we have an established tag?  That means it's supported OR we have at least one published story.
    #
    # Probe `tag.articles` via `taggings_idx` instead of `Article.cached_tagged_with` (`tags_array` GIN),
    # avoiding GIN pending-list scans on rare tags and `articles` sequential scans on high-volume tags.
    # When `OPTIMIZED_TAGGABLE_QUERY` is enabled, also filter fetched `articles` tuples via
    # `array_position` (not `@>` or `ANY`, to preserve the `taggings_idx` plan) so unbackfilled
    # `tags_array` rows match `Articles::Feeds::Tag`.
    #
    # @param tag [Tag]
    # @param offset [Integer, nil]
    # @return [Boolean] whether the tag is supported or has a published story at this offset
    def established?(tag:, offset: 0)
      return true if tag.supported?

      scope = tag.articles.published.from_subforem.where(taggings: { context: "tags" })
      if ENV["OPTIMIZED_TAGGABLE_QUERY"] == "true"
        scope = scope.where("array_position(articles.tags_array, ?) IS NOT NULL", tag.name)
      end
      scope = scope.approved if tag.requires_approval?
      scope = scope.offset(offset) if offset&.positive?
      scope.exists?
    end

    def stories_by_timeframe(stories:)
      if Timeframe::FILTER_TIMEFRAMES.include?(params[:timeframe])
        if params[:timeframe] != "infinity"
          stories = stories.where("published_at > ?", Timeframe.datetime(params[:timeframe]))
        end
        stories.where(score: -20..).order(score: :desc, id: :desc)
      elsif params[:timeframe] == Timeframe::LATEST_TIMEFRAME
        stories.where(score: -20..).order(published_at: :desc)
      else
        # For tags on page 1, constrain to the last 4 months so Postgres
        # can narrow the scan before sorting by hotness_score. Supported tags always
        # have plenty of recent content, so this is safe and avoids scanning the
        # full history of a high-volume tag.
        stories = stories.where("published_at > ?", 3.months.ago) if recent_hotness_window?
        stories.order(hotness_score: :desc).where(home_feed_eligibility_clause)
      end
    end

    def recent_hotness_window?
      @page == 1 && (!user_signed_in? || agent_page_request?)
    end

    # Keeps Postgres from BitmapAnd-ing tags_array with full-history published/published_at
    # bitmaps when no approval or timeframe/recency partial index applies.
    def unbounded_hotness_feed?(tag:)
      !tag.requires_approval? &&
        Timeframe::FILTER_TIMEFRAMES.exclude?(params[:timeframe]) &&
        params[:timeframe] != Timeframe::LATEST_TIMEFRAME &&
        !recent_hotness_window?
    end

    # Same rows as Article.with_at_least_home_feed_minimum_score, but `score + 0` keeps
    # PostgreSQL from turning the OR into a BitmapOr over the featured/favorited/score
    # indexes (~500k rows) only to BitmapAnd it with the much smaller tags_array GIN bitmap.
    def home_feed_eligibility_clause
      [
        "articles.featured = TRUE OR articles.favorited_by_user_id IS NOT NULL OR (articles.score + 0) >= ?",
        Settings::UserExperience.home_feed_minimum_score,
      ]
    end
  end
end
