class CollectionsController < ApplicationController
  ARTICLES_PER_PAGE = 30
  SORT_ORDERS = {
    "oldest" => "COALESCE(crossposted_at, published_at) ASC, articles.id ASC",
    "newest" => "COALESCE(crossposted_at, published_at) DESC, articles.id DESC"
  }.freeze

  def index
    @user = User.find_by!(username: params[:username])
    @collections = @user.collections.non_empty.order(created_at: :desc).to_a
    # Precompute published article counts in one grouped query instead of running
    # a COUNT(*) per collection inside collection_link.
    @collection_article_counts = if @collections.any?
                                   Article.published.from_subforem
                                     .where(collection_id: @collections.map(&:id))
                                     .group(:collection_id)
                                     .count
                                 else
                                   {}
                                 end
  end

  def show
    @collection = Collection.find(params[:id])
    @user = @collection.user
    @sort = SORT_ORDERS.key?(params[:sort]) ? params[:sort] : "oldest"

    base_scope = @collection.articles.from_subforem.published
    # Story cards never read the markdown source, embedding, or search document, so skip those payloads.
    @articles = base_scope
      .limited_column_select
      .includes(:context_notes)
      .order(Arel.sql(SORT_ORDERS.fetch(@sort)))
      .page(params[:page]).per(ARTICLES_PER_PAGE)

    loaded_articles = @articles.to_a
    load_series_overview(base_scope, loaded_articles)
    return unless loaded_articles.empty? && @series_articles_count.positive?

    redirect_to(@sort == "newest" ? "#{@collection.path}?sort=newest" : @collection.path)
  end

  private

  def load_series_overview(base_scope, loaded_articles)
    if loaded_articles.size < ARTICLES_PER_PAGE && @articles.first_page?
      @series_articles_count = loaded_articles.size
      @total_reading_time = loaded_articles.sum { |article| [article.reading_time.to_i, 1].max }
      @first_article = @sort == "newest" ? loaded_articles.last : loaded_articles.first
      return
    end

    count, total = base_scope.pick(Arel.sql("COUNT(*)"), Arel.sql("COALESCE(SUM(GREATEST(reading_time, 1)), 0)"))
    @series_articles_count = count.to_i
    @total_reading_time = total.to_i
    @first_article = first_series_article(base_scope, loaded_articles)
  end

  def first_series_article(base_scope, loaded_articles)
    return unless @articles.first_page?
    return loaded_articles.first if @sort == "oldest"

    base_scope.select(:id, :path, :title, :organization_id, :slug, :subforem_id)
      .order(Arel.sql(SORT_ORDERS.fetch("oldest"))).first
  end
end
