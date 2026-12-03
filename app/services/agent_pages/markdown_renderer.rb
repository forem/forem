module AgentPages
  # Renders an AgentPages::Document (with an optional AdUnit) into clean Markdown
  # with canonical marker comment and YAML front matter.
  class MarkdownRenderer
    def self.render(document, ad_unit: nil)
      new(document, ad_unit: ad_unit).render
    end

    def initialize(document, ad_unit: nil)
      @document = document
      @ad_unit = ad_unit
    end

    def render
      sections = []
      sections << "<!-- forem-agent-page: #{@document.canonical_url} -->" if @document.canonical_url.present?
      sections << front_matter_yaml
      sections << "# #{@document.title}" if @document.title.present?

      body = @document.body_markdown
      ad_markdown = resolved_ad_markdown
      if ad_markdown.present?
        body = MarkdownInserter.insert(body, ad_markdown, placement: @ad_unit.placement)
      end
      sections << body if body.present?

      sections << @document.comments_markdown if @document.comments_markdown.present?
      sections << @document.footer_markdown if @document.footer_markdown.present?

      "#{sections.compact_blank.join("\n\n")}\n"
    end

    private

    def resolved_ad_markdown
      return if @ad_unit.nil?
      return @ad_unit.markdown if @ad_unit.markdown.present?
      return HtmlConverter.from_html(@ad_unit.html) if @ad_unit.html.present?

      nil
    end

    def front_matter_yaml
      data = {
        "title" => @document.title,
        "canonical_url" => @document.canonical_url,
        "content_type" => @document.content_type
      }
      data["description"] = @document.description if @document.description.present?
      data["tags"] = @document.tags if @document.tags.any?
      data["published_at"] = @document.published_at.utc.iso8601 if @document.published_at.present?
      data["updated_at"] = @document.updated_at.utc.iso8601 if @document.updated_at.present?

      @document.metadata.each do |key, value|
        next if value.nil? || (value.respond_to?(:empty?) && value.empty?)

        data[key.to_s] = value
      end

      yaml_body = YAML.dump(data).sub(/\A---\s*\n/, "").strip
      "---\n#{yaml_body}\n---"
    end
  end
end
