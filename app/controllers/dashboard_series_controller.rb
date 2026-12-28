class DashboardSeriesController < ApplicationController
  before_action :set_no_cache_header
  before_action :authenticate_user!

  COLLECTIONS_PER_PAGE = 25
  FILTERS = %w[published draft empty].freeze
  DEFAULT_SORT = "newest".freeze
  SORT_OPTIONS = %w[newest posts-desc name-asc].freeze

  def index
    @locale_param = validated_locale_param
    @query = params[:q].strip.presence if params[:q].is_a?(String)
    @filter = params[:filter].downcase if params[:filter].is_a?(String)
    @filter = nil unless FILTERS.include?(@filter)
    @sort = normalized_sort

    collections = filtered_collections(current_user.collections.personal)
    @collections = sorted_collections(collections).page(page_number_param).per(COLLECTIONS_PER_PAGE).load
    @series_counts = load_series_counts(@collections.map(&:id))
    @public_series_ids = load_public_series_ids(@series_counts)
  end

  def destroy
    deleted = Collection.transaction do
      collection = current_user.collections.personal.lock.find(params[:id])
      collection.destroy! unless collection.articles.exists?
    end

    flash[deleted ? :notice : :alert] = I18n.t("views.dashboard.personal_series.#{deleted ? 'deleted' : 'not_empty'}")
    redirect_to dashboard_series_path(locale: validated_locale_param), status: :see_other
  end

  private

  def validated_locale_param
    locale = request.path_parameters[:locale]
    locale if Constants::Settings::UserExperience::SUPPORTED_LOCALES.key?(locale)
  end

  def normalized_sort
    sort = params[:sort] if params[:sort].is_a?(String)
    sort = DEFAULT_SORT unless SORT_OPTIONS.include?(sort)
    @filter == "empty" && sort == "posts-desc" ? DEFAULT_SORT : sort
  end

  def filtered_collections(scope)
    scope = scope.where("collections.slug ILIKE ?", "%#{Collection.sanitize_sql_like(@query)}%") if @query
    case @filter
    when "published"
      scope.where(Article.published.where("articles.collection_id = collections.id").arel.exists)
    when "draft"
      scope.where(
        Article.where(
          "articles.collection_id = collections.id AND " \
          "(articles.published IS NOT TRUE OR articles.published_at IS NULL)",
        ).arel.exists,
      )
    when "empty"
      scope.where(Article.where("articles.collection_id = collections.id").arel.exists.not)
    else
      scope
    end
  end

  def sorted_collections(scope)
    case @sort
    when "posts-desc"
      scope.order(Arel.sql("(SELECT COUNT(*) FROM articles WHERE articles.collection_id = collections.id) DESC"),
                  id: :desc)
    when "name-asc"
      scope.order(Arel.sql("LOWER(collections.slug) ASC"), id: :desc)
    else
      scope.order(id: :desc)
    end
  end

  def load_series_counts(collection_ids)
    return {} if collection_ids.empty?

    now = Time.current
    published_sql = ActiveRecord::Base.sanitize_sql_array(
      ["COUNT(*) FILTER (WHERE published = TRUE AND published_at <= ?)", now],
    )
    scheduled_sql = ActiveRecord::Base.sanitize_sql_array(
      ["COUNT(*) FILTER (WHERE published = TRUE AND published_at > ?)", now],
    )
    Article.where(collection_id: collection_ids).group(:collection_id)
      .pluck(:collection_id, Arel.sql("COUNT(*)"), Arel.sql(published_sql),
             Arel.sql("COUNT(*) FILTER (WHERE published IS NOT TRUE OR published_at IS NULL)"),
             Arel.sql(scheduled_sql))
      .each_with_object({}) do |(id, total, published, draft, scheduled), hash|
        hash[id] = { total: total.to_i, published: published.to_i, draft: draft.to_i, scheduled: scheduled.to_i }
      end
  end

  def load_public_series_ids(series_counts)
    published_ids = series_counts.filter_map { |id, counts| id if counts[:published].positive? }
    return Set.new if published_ids.empty?

    subforem_scope = Article.from_subforem
    return published_ids.to_set if subforem_scope.where_clause.empty?

    subforem_scope.published.where(collection_id: published_ids).distinct.pluck(:collection_id).to_set
  end
end
