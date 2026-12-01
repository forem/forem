module AgentPages
  module Builders
    class FeedBuilder
      def self.build(stories:, canonical_url:, pinned_article: nil, featured_story: nil,
                     page: 1, timeframe: nil, feed_type: nil)
        new(
          stories: stories,
          canonical_url: canonical_url,
          pinned_article: pinned_article,
          featured_story: featured_story,
          page: page,
          timeframe: timeframe,
          feed_type: feed_type,
        ).build
      end

      def initialize(stories:, canonical_url:, pinned_article: nil, featured_story: nil,
                     page: 1, timeframe: nil, feed_type: nil)
        @stories = Array(stories).compact.select(&:persisted?)
        @pinned_article = pinned_article if pinned_article&.persisted?
        @featured_story = featured_story if featured_story&.persisted?
        @canonical_url = canonical_url
        @page = page.to_i
        @timeframe = timeframe.presence
        @feed_type = feed_type.presence
      end

      def build
        all_stories = deduplicated_stories
        sections = []
        if Settings::Community.community_description.present?
          sections << Settings::Community.community_description.strip
        end
        sections << format_stories(all_stories)

        Document.build(
          canonical_url: @canonical_url,
          title: feed_title,
          content_type: "feed",
          description: Settings::Community.community_description,
          body_markdown: sections.compact_blank.join("\n\n"),
          metadata: {
            community: Settings::Community.community_name,
            page: @page,
            timeframe: @timeframe,
            feed_type: @feed_type,
            articles_count: all_stories.size
          }.compact,
          section: @timeframe || @feed_type || "home",
          updated_at: all_stories.filter_map(&:published_at).max,
        )
      end

      private

      def feed_title
        base = Settings::Community.community_name.presence || "Forem"
        suffix = @timeframe || @feed_type
        suffix.present? ? "#{base} — #{suffix.tr('_', ' ').titleize}" : base
      end

      def deduplicated_stories
        seen = {}
        [@pinned_article, @featured_story, *@stories].compact.each_with_object([]) do |story, list|
          next if seen[story.id]

          seen[story.id] = true
          list << story
        end
      end

      def format_stories(stories)
        return "No published articles currently listed." if stories.empty?

        stories.map { |story| format_story_entry(story) }.join("\n\n")
      end

      def format_story_entry(story)
        author = story_author(story)
        date = story.published_at&.utc&.strftime("%Y-%m-%d")
        tags_str = Array(story.cached_tag_list_array).map { |t| "##{t}" }.join(" ").presence
        meta = [
          ("By #{author}" if author),
          date,
          ("#{story.reading_time} min read" if story.reading_time.to_i.positive?),
          tags_str,
        ].compact.join(" · ")
        "### [#{story.title}](#{URL.article(story)})\n\n#{meta}"
      end

      def story_author(story)
        story.cached_user&.name.presence || story.cached_user&.username.presence ||
          story.user&.name || story.user&.username
      end
    end
  end
end
