class TrendsController < ApplicationController
  MAX_PROMPT_URL_BYTES = 2000
  DEFAULT_SORT = "top".freeze
  TRENDS_LIMIT = 20
  VALID_TAG_NAME = /\A[[:alnum:]]{1,30}\z/
  SORT_ORDERS = {
    "top" => { score: :desc, last_observed_at: :desc, id: :desc },
    "posts" => { articles_count: :desc, score: :desc, last_observed_at: :desc, id: :desc },
    "latest" => { last_observed_at: :desc, score: :desc, id: :desc }
  }.freeze

  before_action :set_cache_control_headers, only: %i[show]
  helper_method :trend_response_path

  def index
    skip_authorization
    @signed_in = user_signed_in?
    @following_only = params[:filter] == "following" && @signed_in
    @sort = SORT_ORDERS.key?(params[:sort]) ? params[:sort] : DEFAULT_SORT
    @selected_tag_name = normalized_tag_name(params[:tag])

    recent_trends = scope_trends_for_index(Trend.where("trends.last_observed_at >= ?", 7.days.ago))
    return if recent_trends.nil?

    @active_trend_tags = Tag.joins(:trends).merge(recent_trends).distinct.order(:name).to_a
    @tag = @active_trend_tags.detect { |tag| tag.name == @selected_tag_name } if @selected_tag_name
    @trends = load_trends(recent_trends)

    return if @following_only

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

  def scope_trends_for_index(recent_trends)
    unless @following_only
      set_cache_control_headers
      return recent_trends
    end

    set_no_cache_header
    response.headers["Cache-Control"] = "private, no-store"
    followed_tag_ids = Follow.follower_tag(current_user.id)
      .where(follower_type: "User", blocked: false, explicit_points: 0..)
      .pluck(:followable_id)
    @has_followed_tags = followed_tag_ids.any?
    return recent_trends.where(tag_id: followed_tag_ids) if @has_followed_tags

    @active_trend_tags = []
    @trends = []
    nil
  end

  def load_trends(recent_trends)
    return [] if @selected_tag_name && @tag.nil?

    scope = recent_trends.includes(:tag)
    scope = scope.where(tag_id: @tag.id) if @tag
    scope.reorder(SORT_ORDERS.fetch(@sort)).limit(TRENDS_LIMIT).to_a
  end

  def normalized_tag_name(raw_tag)
    return unless raw_tag.is_a?(String)

    candidate = raw_tag.strip.downcase
    candidate if candidate.match?(VALID_TAG_NAME)
  end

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
