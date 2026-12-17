module AgentPages
  module Builders
    class PageBuilder
      def self.build(page:, canonical_url: nil)
        new(page: page, canonical_url: canonical_url).build
      end

      def initialize(page:, canonical_url: nil)
        @page = page
        @canonical_url = canonical_url || URL.page(page)
      end

      def build
        body_markdown = if @page.try(:uses_page_template?) && @page.processed_html.present?
                          HtmlConverter.from_html(@page.processed_html)
                        elsif @page.body_markdown.present?
                          HtmlConverter.normalize_article_markdown(
                            @page.body_markdown,
                            fallback_html: @page.processed_html,
                          )
                        elsif @page.processed_html.present?
                          HtmlConverter.from_html(@page.processed_html)
                        elsif @page.body_html.present?
                          HtmlConverter.from_html(@page.body_html)
                        else
                          ""
                        end

        Document.build(
          canonical_url: @canonical_url,
          title: @page.title.presence || @page.slug.to_s.titleize,
          content_type: "page",
          description: @page.description,
          body_markdown: body_markdown,
          metadata: {
            slug: @page.slug
          }.compact,
          organization: @page.organization,
          page_record: @page,
          section: "page",
          updated_at: @page.updated_at,
        )
      end
    end
  end
end
