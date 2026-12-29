module Articles
  # This module is responsible for updating a specific page view for a given article and user.
  #
  # @see Articles::UpdatePageViewsWorker for the sibling that's responsible for recording page
  #      views.
  module PageViewUpdater
    EXTENDED_PAGEVIEW_NUMBER = 60
    # @param article_id [Integer]
    # @param user_id [Integer]
    #
    # @return [TrueClass] if we updated an existing PageView
    # @return [FalseClass] if we did not update a PageView
    #
    # @note Only updates an existing PageView created by Articles::UpdatePageViewsWorker.
    #       Creating a PageView here would omit referrer/domain/user_agent metadata, inflating
    #       "Direct / Unknown" referrer stats and double-counting views once the worker runs.
    #       If a heartbeat arrives while the worker is still queued (e.g. under >15s Sidekiq lag
    #       or during a rolling deploy), this intentionally returns false and drops that 15-second
    #       increment rather than fabricating a referrer-less PageView or enqueuing retry jobs on
    #       PATCH; subsequent heartbeats resume updating once the row exists.
    def self.call(article_id:, user_id:)
      return false if user_id.blank?

      # Don't record views to non-existent or unpublished articles, or author's own views.
      article_row = Article.published.where(id: article_id).pick(:id, :user_id)
      return false if article_row.nil?
      return false if article_row[1] == user_id.to_i

      page_view = PageView.order(created_at: :desc)
        .find_by(article_id: article_id, user_id: user_id)
      return false if page_view.nil?

      new_time_mark = page_view.time_tracked_in_seconds + 15
      page_view.update_column(:time_tracked_in_seconds, new_time_mark)
      if new_time_mark == EXTENDED_PAGEVIEW_NUMBER
        FeedEvent.record_journey_for(page_view.user, article: page_view.article, category: :extended_pageview)
        if user_id
          UpdateUserInterestEmbeddingWorker.perform_async(user_id, article_id, 0.05)
          track_article_read(page_view)
        end
      end

      true
    end

    # Emitted to the CDP so Customer.io can trigger campaigns and score
    # conversion goals off real reading behavior. Fires on the transition to
    # EXTENDED_PAGEVIEW_NUMBER rather than on the >= state, so it is
    # at-most-once per page view row. Unlike the FeedEvent above it carries no
    # feed-click attribution requirement -- any 60-second read counts.
    #
    # Keyed to the reader, not the author: Article#trackable_user_ids resolves
    # to the author, so the event is emitted from the User instead.
    def self.track_article_read(page_view)
      article = page_view.article
      user = page_view.user
      return if article.nil? || user.nil?

      user.track!(
        "article_read",
        {
          "article_id" => article.id,
          "title" => article.title,
          # user_signed_in: false so the canonical public URL (including an
          # organization's custom domain) lands in the payload regardless of
          # the request that triggered the read.
          "url" => URL.article(article, user_signed_in: false),
          "tags" => article.decorate.cached_tag_list_array,
          "author_username" => article.user&.username,
          "organization_id" => article.organization_id,
          "subforem_id" => article.subforem_id
        },
      )
    end
    private_class_method :track_article_read
  end
end
