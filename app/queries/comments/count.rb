# find comments count for an article based on our display rules for signed in users
# the count includes both comments displayed as usual (text), comments displayed as "deleted" or "hidden by post author"
# the count doesn't include comments not displayed at all, which are childless comments that are either:
#   - super low quality: scored below HIDE_THRESHOLD, or below LOW_QUALITY_THRESHOLD and containing a link
#     (mirrors CommentDecorator#super_low_quality), or
#   - soft-deleted via admin_delete (deleted = true with no replies)
# Note: soft-deleted comments WITH children are counted because they render as a "[deleted]" placeholder.

module Comments
  class Count
    def self.call(...)
      new(...).call
    end

    def initialize(article, recalculate: false)
      @article = article
      @recalculate = recalculate
    end

    def call
      if recalculate || article.displayed_comments_count.nil?
        # A comment is completely invisible (not even shown as "[deleted]") when it is childless AND either:
        #   (a) it is super low quality (see CommentDecorator#super_low_quality), or
        #   (b) it was soft-deleted with deleted = true (e.g. via admin_delete on a childless comment).
        # Soft-deleted comments that DO have children are still visible as "[deleted]" placeholders,
        # so those are intentionally included in the displayed count.
        # A comment has children when some ancestry on the article ends with its id (the last ancestry
        # segment is the direct parent). Collecting those parent ids once lets Postgres probe a hashed
        # subplan, instead of rescanning every comment on the article with a LIKE per candidate.
        # The regex always matches, so the subquery never yields NULL and NOT IN is safe.
        count_sql = "SELECT COUNT(id) - COUNT(id) FILTER (" \
                    "WHERE (score < ? OR (score < ? AND processed_html LIKE '%<a%') OR deleted = TRUE) " \
                    "AND c1.id::varchar(255) NOT IN " \
                    "(SELECT substring(c2.ancestry from '[^/]*$') FROM comments c2 " \
                    "WHERE c2.commentable_id = ? AND c2.commentable_type = ? AND c2.ancestry IS NOT NULL)" \
                    ") FROM comments c1 WHERE commentable_id = ? AND commentable_type = ?"
        san_count_sql = Comment.sanitize_sql([count_sql, Comment::HIDE_THRESHOLD, Comment::LOW_QUALITY_THRESHOLD,
                                              @article.id, "Article", @article.id, "Article"])
        displayed_comments_count = Comment.count_by_sql(san_count_sql)
        persist_displayed_comments_count(displayed_comments_count)
      end
      article.displayed_comments_count
    end

    private

    attr_reader :article, :recalculate

    def persist_displayed_comments_count(displayed_comments_count)
      if recalculate
        if article.displayed_comments_count != displayed_comments_count
          article.update_column(:displayed_comments_count, displayed_comments_count)
        end
        return
      end

      # Guard non-forced reader refills with a compare-and-swap so an older read
      # computed before a concurrent comment mutation or forced recount cannot
      # overwrite the newer cached count.
      target = article.respond_to?(:object) ? article.object : article
      scope = Article.where(id: target.id, displayed_comments_count: nil)
      scope = scope.where(last_comment_at: target.last_comment_at) if target.has_attribute?(:last_comment_at)
      scope.update_all(displayed_comments_count: displayed_comments_count)

      target.write_attribute(:displayed_comments_count, displayed_comments_count)
      target.clear_attribute_changes(%i[displayed_comments_count])
    end
  end
end
