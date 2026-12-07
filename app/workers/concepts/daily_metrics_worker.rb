module Concepts
  class DailyMetricsWorker
    include Sidekiq::Job
    sidekiq_options queue: :low_priority, lock: :until_executing, on_conflict: :replace

    def perform(date_str = nil)
      date =
        if date_str.present?
          begin
            Date.parse(date_str)
          rescue Date::Error, ArgumentError
            Rails.logger.error("Concepts::DailyMetricsWorker invalid date_str=#{date_str.inspect}")
            return
          end
        else
          Date.yesterday
        end
      range = date.beginning_of_day..date.end_of_day
      concept_ids = Concept.pluck(:id)
      return if concept_ids.empty?

      articles_by_concept = Article.published
        .joins("INNER JOIN concept_memberships cm ON cm.record_id = articles.id AND cm.record_type = 'Article'")
        .where(published_at: range)
        .group("cm.concept_id")
        .count

      page_views_by_concept = PageView
        .joins("INNER JOIN concept_memberships cm ON cm.record_id = page_views.article_id AND cm.record_type = 'Article'")
        .where(created_at: range)
        .group("cm.concept_id")
        .sum(:counts_for_number_of_views)

      article_reactions_by_concept = Reaction
        .joins("INNER JOIN concept_memberships cm ON cm.record_id = reactions.reactable_id AND cm.record_type = 'Article'")
        .where(reactable_type: "Article", created_at: range)
        .group("cm.concept_id")
        .count

      comment_reactions_by_concept = Reaction
        .joins("INNER JOIN concept_memberships cm ON cm.record_id = reactions.reactable_id AND cm.record_type = 'Comment'")
        .where(reactable_type: "Comment", created_at: range)
        .group("cm.concept_id")
        .count

      direct_comments_by_concept = Comment
        .joins("INNER JOIN concept_memberships cm ON cm.record_id = comments.id AND cm.record_type = 'Comment'")
        .where(created_at: range)
        .group("cm.concept_id")
        .count

      article_comments_by_concept = Comment
        .joins("INNER JOIN concept_memberships cm ON cm.record_id = comments.commentable_id AND cm.record_type = 'Article'")
        .where(commentable_type: "Article", created_at: range)
        .group("cm.concept_id")
        .count

      now = Time.current
      rows = concept_ids.map do |concept_id|
        articles_count = articles_by_concept[concept_id] || 0
        page_views = page_views_by_concept[concept_id] || 0
        reactions_count = (article_reactions_by_concept[concept_id] || 0) +
          (comment_reactions_by_concept[concept_id] || 0)
        comments_count = (direct_comments_by_concept[concept_id] || 0) +
          (article_comments_by_concept[concept_id] || 0)
        popularity_score = (articles_count * 10.0) +
          (reactions_count * 1.0) +
          (comments_count * 2.0) +
          (page_views * 0.1)

        {
          concept_id: concept_id,
          date: date,
          articles_count: articles_count,
          page_views: page_views,
          reactions_count: reactions_count,
          comments_count: comments_count,
          popularity_score: popularity_score,
          created_at: now,
          updated_at: now,
        }
      end

      ConceptDailyMetric.upsert_all(
        rows,
        unique_by: %i[concept_id date],
        update_only: %i[articles_count page_views reactions_count comments_count popularity_score updated_at],
      )
    end
  end
end
