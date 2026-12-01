module AgentPages
  module Builders
    class UserBuilder
      def self.build(user:, profile: nil, pinned_stories: [], stories: [])
        new(user: user, profile: profile, pinned_stories: pinned_stories, stories: stories).build
      end

      def initialize(user:, profile: nil, pinned_stories: [], stories: [])
        @user = user
        @profile = profile || user.profile
        @pinned_stories = Array(pinned_stories).compact
        @stories = Array(stories).compact
      end

      def build
        sections = []
        sections << @profile.summary.strip if @profile&.summary.present?
        sections << profile_links_markdown if profile_links.any?
        sections << stories_section("Pinned Articles", @pinned_stories) if @pinned_stories.any?
        sections << stories_section("Published Articles", @stories) if @stories.any?
        sections << "No published articles yet." if @pinned_stories.empty? && @stories.empty?

        Document.build(
          canonical_url: URL.user(@user),
          title: "#{@user.name} (@#{@user.username})",
          content_type: "user_profile",
          description: @profile&.summary,
          body_markdown: sections.compact_blank.join("\n\n"),
          metadata: {
            username: @user.username,
            name: @user.name,
            joined_at: @user.created_at&.utc&.iso8601,
            articles_count: @user.articles_count
          }.compact,
          section: "profile",
          updated_at: @user.profile_updated_at || @user.updated_at,
        )
      end

      private

      def profile_links
        links = []
        links << "[Website](#{@profile.website_url})" if @profile&.website_url.present?
        links << "[GitHub](https://github.com/#{@user.github_username})" if @user.github_username.present?
        links << "[X/Twitter](https://x.com/#{@user.twitter_username})" if @user.twitter_username.present?
        links
      end

      def profile_links_markdown
        "Links: #{profile_links.join(' · ')}"
      end

      def stories_section(heading, list)
        lines = ["## #{heading}"]
        list.each do |story|
          date = story.published_at&.utc&.strftime("%Y-%m-%d")
          tags_str = Array(story.cached_tag_list_array).map { |t| "##{t}" }.join(" ")
          meta = [date, tags_str.presence].compact.join(" · ")
          lines << "- [#{story.title}](#{URL.article(story)})#{meta.present? ? " (#{meta})" : ''}"
        end
        lines.join("\n")
      end
    end
  end
end
