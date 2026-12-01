module AgentPages
  module Builders
    class ArticleBuilder
      TOP_COMMENTS_LIMIT = 10

      def self.build(article:, comments_count: nil, collection_articles: nil)
        new(article: article, comments_count: comments_count, collection_articles: collection_articles).build
      end

      def initialize(article:, comments_count: nil, collection_articles: nil)
        @article = article
        @comments_count = comments_count
        @collection_articles = collection_articles
      end

      def build
        raw_markdown = fetch_body_markdown
        body_markdown = HtmlConverter.normalize_article_markdown(
          raw_markdown,
          fallback_html: @article.processed_html_final,
        )

        Document.build(
          canonical_url: canonical_url,
          title: @article.title,
          content_type: "article",
          description: @article.description,
          body_markdown: body_markdown,
          metadata: article_metadata,
          tags: @article.cached_tag_list_array,
          published_at: @article.published_at,
          updated_at: @article.edited_at || @article.updated_at,
          article: @article,
          organization: @article.organization,
          comments_markdown: build_comments_markdown,
          footer_markdown: build_series_markdown,
        )
      end

      private

      def fetch_body_markdown
        if @article.has_attribute?(:body_markdown) && @article.body_markdown.present?
          @article.body_markdown
        elsif @article.id.present?
          Article.where(id: @article.id).pick(:body_markdown)
        end
      end

      def canonical_url
        URL.article(@article)
      rescue StandardError
        URL.url(@article.path)
      end

      def article_metadata
        meta = {
          author: @article.user&.name,
          author_username: @article.user&.username,
          author_url: (@article.user ? URL.user(@article.user) : nil),
          organization: @article.organization&.name,
          organization_url: (@article.organization ? URL.organization(@article.organization) : nil),
          reading_time_minutes: @article.reading_time,
          reactions_count: @article.public_reactions_count,
          comments_count: @comments_count || @article.comments_count
        }
        if @article.canonical_url.present? && @article.canonical_url != canonical_url
          meta[:original_canonical_url] = @article.canonical_url
        end
        if @article.respond_to?(:ai_disclosure_level) && @article.ai_disclosure_level.present? &&
            @article.ai_disclosure_level != "not_disclosed"
          meta[:ai_disclosure_level] = @article.ai_disclosure_level
        end
        meta.compact
      end

      def build_series_markdown
        return if @collection_articles.blank? || @collection_articles.size <= 1

        lines = ["## Series: #{@article.collection&.slug || 'Related Parts'}"]
        @collection_articles.each_with_index do |item, index|
          marker = item.id == @article.id ? " (Current)" : ""
          lines << "#{index + 1}. [#{item.title}](#{URL.article(item)})#{marker}"
        end
        lines.join("\n")
      end

      def build_comments_markdown
        count = (@comments_count || @article.comments_count).to_i
        return unless count.positive?

        comments = @article.comments
          .where(deleted: false, hidden_by_commentable_user: false)
          .where("score >= 0")
          .includes(:user)
          .order(score: :desc, created_at: :asc)
          .limit(TOP_COMMENTS_LIMIT)
          .to_a
        return if comments.empty?

        blocks = ["## Discussion (#{count} comments)"]
        comments.each do |comment|
          author = comment.user&.name || comment.user&.username || "Anonymous"
          date = comment.created_at&.utc&.strftime("%Y-%m-%d")
          comment_md = HtmlConverter.normalize_article_markdown(
            comment.body_markdown,
            fallback_html: comment.processed_html_final,
          )
          next if comment_md.blank?

          blocks << "### #{author} (#{date})\n\n#{comment_md}"
        end

        blocks.size > 1 ? blocks.join("\n\n") : nil
      end
    end
  end
end
