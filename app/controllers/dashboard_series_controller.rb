class DashboardSeriesController < ApplicationController
  before_action :set_no_cache_header
  before_action :authenticate_user!

  COLLECTIONS_PER_PAGE = 25

  def index
    @collections = current_user.collections.personal.order(id: :desc)
      .page(page_number_param).per(COLLECTIONS_PER_PAGE).load
    @article_counts = Article.where(collection_id: @collections.map(&:id)).group(:collection_id).count
  end

  def destroy
    deleted = Collection.transaction do
      collection = current_user.collections.personal.lock.find(params[:id])
      collection.destroy! unless collection.articles.exists?
    end

    if deleted
      flash[:notice] = I18n.t("views.dashboard.personal_series.deleted")
    else
      flash[:alert] = I18n.t("views.dashboard.personal_series.not_empty")
    end
    redirect_to dashboard_series_path, status: :see_other
  end
end
