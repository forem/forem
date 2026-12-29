class TrendsController < ApplicationController
  MAX_PROMPT_URL_BYTES = 2000

  before_action :set_cache_control_headers, only: %i[index show]
  helper_method :trend_response_path

  def index
    skip_authorization
    @active_trend_tags = Tag.joins(:trends)
      .merge(Trend.where("trends.last_observed_at >= ?", 7.days.ago))
      .distinct
      .order(:name)

    if params[:tag].present?
      @tag = Tag.find_by(name: params[:tag])
      @trends = Trend.hot_and_recent.includes(:tag).where(tag: @tag).limit(20)
    else
      @trends = Trend.hot_and_recent.includes(:tag).limit(20)
    end

    set_surrogate_key_header Trend.table_key, *@trends.map(&:record_key), *@active_trend_tags.map(&:record_key)
  end

  def show
    skip_authorization
    # Saved citations need this lookup even if the writing shortcut is removed.
    # Parameterized slugs never contain a colon, even for numeric names.
    trend_id = params[:slug][/\Aid:(\d+)\z/, 1]
    @trend = trend_id ? Trend.find(trend_id) : Trend.find_by!(slug: params[:slug])
    @articles = Article.published
      .limited_column_select
      .joins(:trend_memberships)
      .where(trend_memberships: { trend_id: @trend.id })
      .order("trend_memberships.distance ASC, articles.score DESC")
      .page(params[:page])
      .per(18)
    set_surrogate_key_header @trend.record_key, *@articles.map(&:record_key)
  end

  private

  def trend_response_path(trend, question)
    quote = question.squish
    # Leave questions that can open a fence, embed content or create links on the trend page.
    return if quote.start_with?("```", "~~~")
    return if quote.match?(%r{---|[\\<>{}\[\]@]|://|www\.}i)
    # The Markdown sanitizer decodes these entities to "{" before Liquid parses the quote.
    return if quote.match?(/&(?:#0*123|#x0*7b|lbrace|lcub);/i)

    locale = request.path_parameters[:locale]
    source = helpers.app_url(trending_path("id:#{trend.id}", locale: locale))
    # V2 splits prefills on every "---". Markdown escapes preserve hyphens in the rendered URL.
    source = source.gsub(/-{3,}/) { |hyphens| "\\-" * hyphens.length }

    # Both editors accept front matter. Blank title and tags leave those choices to the author.
    prefill = <<~MARKDOWN
      ---
      title:
      published: false
      tags:
      ---

      > #{quote}
      >
      > [#{t('trends.show.source')}](#{source})
    MARKDOWN

    path = new_path(prefill: prefill, locale: locale)
    path if path.bytesize <= MAX_PROMPT_URL_BYTES
  end
end
