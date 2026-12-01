module AgentPages
  module Builders
    class TagBuilder
      def self.build(tag:, stories:, page: 1, timeframe: nil, canonical_url: nil)
        new(tag: tag, stories: stories, page: page, timeframe: timeframe, canonical_url: canonical_url).build
      end

      def initialize(tag:, stories:, page: 1, timeframe: nil, canonical_url: nil)
        @tag = tag
        @stories = Array(stories).compact
        @page = page.to_i
        @timeframe = timeframe.presence
        @canonical_url = canonical_url || URL.url("/t/#{tag.name}")
      end

      def build
        sections = []
        sections << @tag.short_summary.strip if @tag.short_summary.present?
        if @tag.wiki_body_markdown.present?
          sections << HtmlConverter.normalize_article_markdown(@tag.wiki_body_markdown)
        end
        sections << format_stories_list

        Document.build(
          canonical_url: @canonical_url,
          title: "##{@tag.pretty_name.presence || @tag.name} — #{Settings::Community.community_name}",
          content_type: "tag",
          description: @tag.short_summary,
          body_markdown: sections.compact_blank.join("\n\n"),
          metadata: {
            tag: @tag.name,
            page: @page,
            timeframe: @timeframe,
            articles_count: @stories.size
          }.compact,
          tags: [@tag.name],
          section: "tag:#{@tag.name}",
          updated_at: @stories.filter_map(&:published_at).max || @tag.updated_at,
          footer_markdown: pagination_markdown,
        )
      end

      private

      def format_stories_list
        return "No published articles found for ##{@tag.name}." if @stories.empty?

        lines = ["## Articles"]
        @stories.each do |story|
          lines << format_story_item(story)
        end
        lines.join("\n\n")
      end

      def format_story_item(story)
        entry = "### [#{story.title}](#{URL.article(story)})\n\n#{story_metadata_line(story)}"
        description = story.try(:description).to_s.strip
        description.present? ? "#{entry}\n\n#{description}" : entry
      end

      def story_metadata_line(story)
        author = story_author(story)
        date = story.published_at&.utc&.strftime("%Y-%m-%d")
        tags_str = Array(story.cached_tag_list_array).map { |t| "##{t}" }.join(" ").presence
        [
          ("By #{author}" if author),
          date,
          ("#{story.reading_time} min read" if story.reading_time.to_i.positive?),
          ("#{story.public_reactions_count} reactions" if story.public_reactions_count.to_i.positive?),
          ("#{story.comments_count} comments" if story.comments_count.to_i.positive?),
          tags_str,
        ].compact.join(" · ")
      end

      def story_author(story)
        story.cached_user&.name.presence || story.cached_user&.username.presence ||
          story.user&.name || story.user&.username
      end

      def pagination_markdown
        links = []
        links << "[Previous page](#{paginated_url(@page - 1)})" if @page > 1
        links << "[Next page](#{paginated_url(@page + 1)})" if @stories.any?
        links.any? ? links.join(" | ") : nil
      end

      def paginated_url(page)
        path = if Timeframe::FILTER_TIMEFRAMES.include?(@timeframe)
                 "/t/#{@tag.name}/top/#{@timeframe}"
               elsif @timeframe == Timeframe::LATEST_TIMEFRAME
                 "/t/#{@tag.name}/latest"
               else
                 "/t/#{@tag.name}"
               end
        URL.url("#{path}?page=#{page}")
      end
    end
  end
end
