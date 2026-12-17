module AgentPages
  module Builders
    class PodcastBuilder
      def self.build_index(podcast:, episodes:)
        sections = []
        sections << podcast.description.strip if podcast.description.present?
        sections << "Feed URL: #{podcast.feed_url}" if podcast.feed_url.present?

        list = Array(episodes).compact
        if list.any?
          lines = ["## Episodes"]
          list.each do |episode|
            date = episode.published_at&.utc&.strftime("%Y-%m-%d")
            lines << "- [#{episode.title}](#{URL.url(episode.path)})#{date ? " (#{date})" : ''}"
          end
          sections << lines.join("\n")
        end

        Document.build(
          canonical_url: URL.url("/#{podcast.slug}"),
          title: podcast.title,
          content_type: "podcast",
          description: podcast.description,
          body_markdown: sections.compact_blank.join("\n\n"),
          metadata: { podcast_slug: podcast.slug },
          section: "podcast",
          updated_at: list.filter_map(&:published_at).max || podcast.updated_at,
        )
      end

      def self.build_episode(podcast:, episode:)
        sections = []
        sections << "Podcast: [#{podcast.title}](#{URL.url("/#{podcast.slug}")})"
        sections << "Audio: [Listen](#{episode.media_url})" if episode.media_url.present?
        sections << HtmlConverter.from_html(episode.body) if episode.body.present?
        sections << episode.summary.strip if episode.summary.present? && episode.body.blank?

        Document.build(
          canonical_url: URL.url(episode.path),
          title: episode.title,
          content_type: "podcast_episode",
          description: episode.summary,
          body_markdown: sections.compact_blank.join("\n\n"),
          metadata: {
            podcast: podcast.title,
            podcast_slug: podcast.slug,
            media_url: episode.media_url.presence
          }.compact,
          published_at: episode.published_at,
          updated_at: episode.updated_at,
          section: "podcast",
        )
      end
    end
  end
end
