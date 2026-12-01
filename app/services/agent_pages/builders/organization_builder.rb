module AgentPages
  module Builders
    class OrganizationBuilder
      def self.build(organization:, org_page: nil, pinned_stories: [], stories: [], canonical_url: nil)
        new(
          organization: organization,
          org_page: org_page,
          pinned_stories: pinned_stories,
          stories: stories,
          canonical_url: canonical_url,
        ).build
      end

      def initialize(organization:, org_page: nil, pinned_stories: [], stories: [], canonical_url: nil)
        @organization = organization
        @org_page = org_page
        @pinned_stories = Array(pinned_stories).compact
        @stories = Array(stories).compact
        @canonical_url = canonical_url || URL.organization(organization)
      end

      def build
        sections = []
        sections << @organization.summary.strip if @organization.summary.present?

        if @org_page.present?
          readme_md = org_page_markdown
          sections << readme_md if readme_md.present?
        else
          sections << stories_section("Pinned Articles", @pinned_stories) if @pinned_stories.any?
          sections << stories_section("Articles", @stories) if @stories.any?
        end

        Document.build(
          canonical_url: @canonical_url,
          title: @org_page&.title.presence || @organization.name,
          content_type: "organization",
          description: @org_page&.description.presence || @organization.summary,
          body_markdown: sections.compact_blank.join("\n\n"),
          metadata: {
            organization: @organization.name,
            slug: @organization.slug,
            url: @organization.url.presence
          }.compact,
          organization: @organization,
          page_record: @org_page,
          section: "organization",
          updated_at: @org_page&.updated_at || @organization.updated_at,
        )
      end

      private

      def org_page_markdown
        if @org_page.try(:uses_page_template?) && @org_page.processed_html.present?
          HtmlConverter.from_html(@org_page.processed_html)
        else
          HtmlConverter.normalize_article_markdown(
            @org_page.body_markdown,
            fallback_html: @org_page.processed_html,
          )
        end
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
