module Articles
  class MarkdownExportsController < ApplicationController
    MAX_FILENAME_LENGTH = 80
    QUOTED_FRONT_MATTER_KEYS = %w[title description].freeze
    private_constant :MAX_FILENAME_LENGTH, :QUOTED_FRONT_MATTER_KEYS

    before_action :authenticate_user!
    before_action :check_suspended
    before_action :set_no_cache_header
    after_action :verify_authorized

    def show
      @article = Article.includes(:user, :collection).find(params[:id])
      authorize @article, :edit?

      send_data(
        markdown_document(@article),
        filename: export_filename(@article),
        type: "text/markdown; charset=utf-8",
        disposition: "attachment",
      )
    end

    private

    def markdown_document(article)
      source = article.body_markdown.to_s
      return source if article.processed_content&.has_front_matter?

      yaml_body = dump_front_matter(front_matter_for(article))
      body = source.gsub(/\r\n?/, "\n").sub(/\A\n+/, "").sub(/\n+\z/, "")
      return "---\n#{yaml_body}\n---\n" if body.blank?

      "---\n#{yaml_body}\n---\n\n#{body}\n"
    end

    def front_matter_for(article)
      {
        "title" => single_line(article.title).to_s,
        "published" => article.published?,
        "description" => single_line(article.description),
        "tags" => single_line(article.cached_tag_list),
        "cover_image" => single_line(article.main_image),
        "canonical_url" => single_line(article.canonical_url),
        "series" => single_line(article.series),
        "published_at" => (article.published_at&.utc&.iso8601 if article.published?)
      }.compact
    end

    def dump_front_matter(front_matter)
      tree = Psych::Visitors::YAMLTree.create
      tree << front_matter
      tree.tree.children.first.root.children.each_slice(2) do |key, value|
        next unless QUOTED_FRONT_MATTER_KEYS.include?(key.value)

        value.plain = false
        value.quoted = true
        value.style = Psych::Nodes::Scalar::DOUBLE_QUOTED
      end
      tree.tree.yaml(nil, line_width: -1).sub(/\A---\s*\n/, "").chomp
    end

    def single_line(value)
      value.to_s.gsub(/\s*[\r\n]+\s*/, " ").strip.presence
    end

    def export_filename(article)
      base = article.title.to_s.parameterize.presence ||
        article.slug.to_s.parameterize.presence ||
        "article-#{article.id}"
      base = base.first(MAX_FILENAME_LENGTH).sub(/-+\z/, "").presence || "article-#{article.id}"
      "#{base}.md"
    end
  end
end
