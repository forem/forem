module AgentPages
  module Builders
    # Generic fallback builder that converts any public rendered HTML page into a
    # clean AgentPages::Document so `?agent_view=1` and live agent routing work on
    # every public Forem page (e.g. /events, /tags, /about, custom controller pages).
    class HtmlFallbackBuilder
      def self.build(html:, canonical_url:, fallback_title: nil)
        new(html: html, canonical_url: canonical_url, fallback_title: fallback_title).build
      end

      def initialize(html:, canonical_url:, fallback_title: nil)
        @html = html.to_s
        @canonical_url = canonical_url.to_s
        @fallback_title = fallback_title
      end

      def build
        doc = Nokogiri::HTML(@html)
        title = doc.at_css("title")&.text&.strip.presence || @fallback_title || Settings::Community.community_name
        description = doc.at_css("meta[name='description']")&.[]("content")&.strip.presence
        canonical = doc.at_css("link[rel='canonical']")&.[]("href")&.strip.presence || @canonical_url
        body_markdown = HtmlConverter.from_html(@html, prefer_main_content: true)

        Document.build(
          canonical_url: canonical,
          title: title,
          content_type: "page",
          description: description,
          body_markdown: body_markdown,
          section: "page",
        )
      end
    end
  end
end
