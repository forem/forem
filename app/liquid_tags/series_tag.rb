# Embeds a series' table of contents in any post, page, or comment. Takes a series URL, relative path, or ID:
#   {% series https://example.com/username/series/123 %}, {% series /username/series/123 %}, {% series 123 %}
class SeriesTag < LiquidTagBase
  PARTIAL = "liquids/series".freeze
  MAX_PARTS = 10
  SERIES_REGEXP = %r{\A(?:(?:https?://(?<domain>[^/?#\s]+)/|/)?[^/?#\s]+/series/)?(?<id>\d+)/?(?:[?#]\S*)?\z}
  VALID_DOMAINS = -> { ([Settings::General.app_domain] + Subforem.cached_domains).compact.map(&:downcase) }
  # Same reading order as the series switcher on article pages and the series page.
  READING_ORDER = Arel.sql("COALESCE(articles.crossposted_at, articles.published_at) ASC, articles.id ASC")

  def initialize(_tag_name, input, parse_context)
    super
    source = parse_context.partial_options[:source]
    article = source if source.is_a?(Article)
    @current_article_id = article&.id
    # Full URLs must point at this Forem or a subforem, never at another site that reuses the series ID.
    match = strip_tags(input).match(SERIES_REGEXP)
    on_site = match && (match[:domain].nil? || VALID_DOMAINS.call.include?(match[:domain].downcase))
    @collection = Collection.includes(:user).find_by(id: match[:id]) if on_site
    # Load every part once, scoped like the series page on the host post's subforem (a comment's is its post's).
    scope = (@collection&.articles || Article.none).published.from_subforem(source.try(:subforem_id))
    @parts = scope.order(READING_ORDER).select(:id, :path, :title).to_a
    # Liquid renders before the post is saved, so a renamed host post lists its new title, not the stored one.
    @parts.detect { |part| part.id == @current_article_id }&.title = article.title if article&.title.present?
    raise StandardError, I18n.t("liquid_tags.series_tag.not_found") if @parts.empty?
  end

  def render(_context)
    ApplicationController.render(
      partial: PARTIAL,
      locals: { collection: @collection, parts: @parts, current_article_id: @current_article_id },
    )
  end
end

Liquid::Template.register_tag("series", SeriesTag)
