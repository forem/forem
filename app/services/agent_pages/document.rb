module AgentPages
  # Normalized representation of a Forem page ready to render as Markdown or slim HTML
  # for AI agents and `?agent_view=` previews.
  Document = Data.define(
    :canonical_url,
    :title,
    :content_type,
    :description,
    :body_markdown,
    :metadata,
    :tags,
    :published_at,
    :updated_at,
    :article,
    :organization,
    :page_record,
    :section,
    :comments_markdown,
    :footer_markdown,
  ) do
    def self.build(
      canonical_url:,
      title:,
      content_type:,
      body_markdown:,
      description: nil,
      metadata: {},
      tags: [],
      published_at: nil,
      updated_at: nil,
      article: nil,
      organization: nil,
      page_record: nil,
      section: "",
      comments_markdown: nil,
      footer_markdown: nil
    )
      new(
        canonical_url: canonical_url.to_s,
        title: title.to_s.strip,
        content_type: content_type.to_s,
        description: description.presence&.to_s&.strip,
        body_markdown: body_markdown.to_s.strip,
        metadata: metadata.to_h,
        tags: Array(tags).map(&:to_s).compact_blank.uniq,
        published_at: published_at,
        updated_at: updated_at,
        article: article,
        organization: organization,
        page_record: page_record,
        section: section.to_s,
        comments_markdown: comments_markdown.presence&.to_s&.strip,
        footer_markdown: footer_markdown.presence&.to_s&.strip,
      )
    end

    def article_placement?
      article.present?
    end

    def billboard_placement_area
      article_placement? ? "agent_post" : "agent_page"
    end

    def decision_page_payload
      {
        canonical: canonical_url,
        content_type: content_type,
        section: section,
        tags: tags,
        published_at: published_at&.utc&.iso8601,
        updated_at: updated_at&.utc&.iso8601
      }.compact
    end
  end
end
