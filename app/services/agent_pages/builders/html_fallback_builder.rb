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
        extracted_title, description, extracted_canonical, body_markdown =
          ForemNative.agent_pages_extract_html_fallback(@html) || legacy_extract

        title = extracted_title || @fallback_title || Settings::Community.community_name
        canonical = extracted_canonical || @canonical_url

        Document.build(
          canonical_url: canonical,
          title: title,
          content_type: "page",
          description: description,
          body_markdown: body_markdown,
          section: "page",
        )
      end

      private

      def legacy_extract
        doc = Nokogiri::HTML(@html)
        title = doc.at_css("title")&.text&.strip.presence
        description = doc.at_css("meta[name='description']")&.[]("content")&.strip.presence
        canonical = doc.at_css("link[rel='canonical']")&.[]("href")&.strip.presence
        body_markdown = @html.blank? ? "" : HtmlConverter.from_nokogiri_doc(doc, prefer_main_content: true)
        [title, description, canonical, body_markdown]
      end
    end
  end
end
