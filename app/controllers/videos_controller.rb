class VideosController < ApplicationController
  after_action :verify_authorized, except: %i[index]
  before_action :throttle_unauthenticated_video_search, only: %i[index]
  before_action :set_cache_control_headers, only: %i[index]

  DEFAULT_SORT = "trending".freeze
  VIDEOS_PER_PAGE = 24
  MAX_PAGE = 1000
  MAX_QUERY_LENGTH = 200
  SEARCH_THROTTLE_LIMIT = 30
  SEARCH_THROTTLE_PERIOD = 60
  SORT_ORDERS = {
    "trending" => { hotness_score: :desc, id: :desc },
    "latest" => { published_at: :desc, id: :desc },
    "shortest" => Arel.sql(
      "CASE WHEN articles.video_duration_in_seconds > 0 THEN articles.video_duration_in_seconds END ASC NULLS LAST, " \
      "articles.published_at DESC, articles.id DESC",
    )
  }.freeze
  INDEX_COLUMNS = %i[
    id video path title video_thumbnail_url user_id video_duration_in_seconds published_at crossposted_at
  ].freeze
  private_constant :SORT_ORDERS, :INDEX_COLUMNS

  helper_method :videos_browse_path, :video_tag_link_style

  def index
    @sort = params[:sort].is_a?(String) && SORT_ORDERS.key?(params[:sort]) ? params[:sort] : DEFAULT_SORT
    @query = params[:q].strip.first(MAX_QUERY_LENGTH).strip.presence if params[:q].is_a?(String)
    @page = [page_number_param, 1].max
    locale = request.path_parameters[:locale]
    @locale_param = locale if Constants::Settings::UserExperience::SUPPORTED_LOCALES.key?(locale)
    @tag = Tag.find_by(name: params[:tag].downcase) if params[:tag].is_a?(String) && params[:tag].present?
    @popular_tags = Tag.from_subforem.order(hotness_score: :desc).limit(25).to_a unless @tag

    @video_articles, @has_more_videos = load_video_page

    set_surrogate_key_header "videos", Article.table_key, @tag&.record_key, @video_articles.map(&:record_key)
  end

  def new
    authorize :video
  end

  def create
    authorize :video
    @article = ArticleWithVideoCreationService.new(article_params, current_user).create!

    redirect_to "#{@article.path}/edit"
  end

  private

  def load_video_page
    return [[], false] if @page > MAX_PAGE

    batch = scoped_video_articles.includes(:user).select(INDEX_COLUMNS).order(SORT_ORDERS.fetch(@sort))
      .limit(VIDEOS_PER_PAGE + 1).offset((@page - 1) * VIDEOS_PER_PAGE).to_a
    [batch.first(VIDEOS_PER_PAGE), @page < MAX_PAGE && batch.size > VIDEOS_PER_PAGE]
  end

  def scoped_video_articles
    relation = Article.with_video.from_subforem
    relation = relation.cached_tagged_with(@tag.name) if @tag
    @query ? relation.where("articles.title ILIKE ?", "%#{Article.sanitize_sql_like(@query)}%") : relation
  end

  def videos_browse_path(tag: @tag&.name, sort: nil, query: nil, page: nil)
    base = tag.present? ? "/t/#{ERB::Util.url_encode(tag)}/videos" : "/videos"
    base = "/locale/#{@locale_param}#{base}" if @locale_param.present?
    params_hash = {
      sort: (sort if sort.present? && sort != DEFAULT_SORT),
      q: query.presence,
      page: (page if page.to_i > 1)
    }.compact
    params_hash.empty? ? base : "#{base}?#{params_hash.to_query}"
  end

  def throttle_unauthenticated_video_search
    return unless params[:q].is_a?(String) && params[:q].strip.present?
    return if user_signed_in?

    now = Time.current.to_i
    cache_key = "videos_search_throttle:#{video_search_client_ip}:#{now / SEARCH_THROTTLE_PERIOD}"
    count = Rails.cache.increment(cache_key, 1, expires_in: SEARCH_THROTTLE_PERIOD + 1)
    return unless count && count > SEARCH_THROTTLE_LIMIT

    request.session_options[:skip] = true
    response.headers["Cache-Control"] = "no-store"
    response.headers["Retry-After"] = (SEARCH_THROTTLE_PERIOD - (now % SEARCH_THROTTLE_PERIOD)).to_s
    head :too_many_requests
  end

  def video_search_client_ip
    fastly_ip = request.headers["Fastly-Client-IP"].to_s.strip.presence
    return fastly_ip if ApplicationConfig["FASTLY_API_KEY"].present? && fastly_ip

    request.remote_ip
  end

  def video_tag_link_style(tag)
    raw = helpers.tag_colors(tag)[:background].presence || Settings::UserExperience.primary_brand_color_hex
    color = raw.to_s.strip
    color = color.gsub(/[[:xdigit:]]/) { |digit| digit * 2 } if color.match?(/\A#[[:xdigit:]]{3}\z/)
    faded = Color::CompareHex.new([color]).opacity(0.1)
    "--tag-bg: #{faded}; --tag-prefix: #{color}; --tag-bg-hover: #{faded}; --tag-prefix-hover: #{color};"
  end

  def article_params
    params.require(:article).permit(:video)
  end
end
