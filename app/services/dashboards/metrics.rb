module Dashboards
  # Navigation always belongs to the signed-in viewer. The authorized article
  # scope can instead belong to an organization or a user an admin is viewing.
  class Metrics
    def initialize(viewer)
      @viewer = viewer
    end

    def counts(posts: nil)
      {
        posts: posts || @viewer.articles.from_subforem.full_posts.where(archived: false).count,
        series: @viewer.collections.non_empty.count,
        followers: @viewer.good_standing_followers_count,
        following_tags: @viewer.cached_followed_tag_names.size,
        following_users: @viewer.following_users_count,
        following_orgs: @viewer.following_orgs_count,
        hidden_tags: @viewer.cached_antifollowed_tag_names.size,
        agent_sessions: @viewer.agent_sessions_count,
        embed_pages: @viewer.can_manage_embed_pages? ? @viewer.pages.embed_html.count : nil,
        gems: FeatureFlag.enabled?(:community_favorites) ? @viewer.favorite_allowance_for_client : nil
      }.compact
    end

    def overview(articles, own_posts:)
      # Include archived posts in the totals, but only visible full posts in
      # the Posts badge. Reuse the scan on the default personal dashboard.
      reactions, comments, views, posts = articles.pick(
        Arel.sql("SUM(articles.public_reactions_count)"),
        Arel.sql("SUM(articles.comments_count)"),
        Arel.sql("SUM(articles.page_views_count)"),
        Arel.sql("COUNT(*) FILTER (WHERE NOT articles.archived)"),
      )

      {
        counts: counts(posts: own_posts ? posts : nil),
        summary: { reactions: reactions.to_i, comments: comments.to_i, views: views.to_i > 500 ? views : nil }
      }
    end
  end
end
