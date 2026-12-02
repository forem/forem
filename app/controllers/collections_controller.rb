class CollectionsController < ApplicationController
  ARTICLES_PER_PAGE = 30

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
    # Story cards never read the markdown source, embedding, or search document, so skip those payloads.
    @articles = @collection.articles.from_subforem.published
      .limited_column_select
      .includes(:context_notes)
      .order(Arel.sql("COALESCE(crossposted_at, published_at) ASC, articles.id ASC"))
      .page(params[:page]).per(ARTICLES_PER_PAGE)
  end
end
