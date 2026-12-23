class UserEmbedPagesController < ApplicationController
  include EmbedPageEditor

  before_action :set_no_cache_header
  before_action :authenticate_user!
  before_action :require_embed_pages_access!
  before_action :set_page, only: %i[edit update destroy]

  def index
    @embed_pages = current_user.ordered_embed_pages.select(:id, :title, :description, :slug).load
  end

  def new
    @page = current_user.pages.build(template: Page::EMBED_HTML_TEMPLATE)
    render_embed_editor
  end

  def edit
    render_embed_editor
  end

  def create
    build_embed_page
    current_user.rate_limiter.consume!(:embed_page_creation)

    if @page.errors.none? && @page.save
      return render_saved_embed if request.format.json?

      flash[:success] = I18n.t("views.dashboard.embed_pages.created")
      redirect_to dashboard_embed_pages_path
    else
      render_page_errors
    end
  rescue RateLimitChecker::LimitReached => e
    @page.errors.add(:base, e.message)
    render_page_errors
  end

  def update
    assign_embed_page_updates
    current_user.rate_limiter.consume!(:embed_page_update)

    if @page.errors.none? && @page.save
      return render_saved_embed if request.format.json?

      flash[:success] = I18n.t("views.dashboard.embed_pages.updated")
      redirect_to dashboard_embed_pages_path
    else
      render_page_errors
    end
  rescue RateLimitChecker::LimitReached => e
    @page.errors.add(:base, e.message)
    render_page_errors
  end

  def destroy
    @page.destroy!
    flash[:success] = I18n.t("views.dashboard.embed_pages.deleted")
    redirect_to dashboard_embed_pages_path
  end

  def preview
    current_user.rate_limiter.consume!(:embed_page_preview)
    result = Pages::EmbedHtmlWrapper.preview_result(params[:body_html])
    render json: result[:json], status: result[:status]
  rescue RateLimitChecker::LimitReached => e
    render json: { error: e.message }, status: :too_many_requests
  end

  private

  def embed_editor_options
    {
      owner: current_user, prefix: "user", owner_name: "@#{current_user.username}",
      slug_prefix: "#{current_user.username}/embed/",
      index_path: dashboard_embed_pages_path,
      new_path: new_dashboard_embed_page_path,
      edit_path: ->(page) { edit_dashboard_embed_page_path(page) },
      update_path: @page.persisted? && dashboard_embed_page_path(@page),
      preview_path: preview_dashboard_embed_pages_path
    }
  end

  def require_embed_pages_access!
    not_found unless current_user.embed_pages_enabled?
    return if current_user.registered? && !current_user.actively_spam_or_suspended? && !current_user.limited?

    not_authorized
  end

  def set_page
    @page = current_user.pages.embed_html.find(params[:id])
  end

  def build_embed_page
    @page = current_user.pages.build(embed_page_params)
    @page.template = Page::EMBED_HTML_TEMPLATE
    @page.position = 0
    @page.description = default_page_description if @page.description.blank?

    suffix = normalized_slug_suffix
    if suffix.blank?
      @page.errors.add(:slug, I18n.t("models.page.slug_blank"))
      return
    end

    @page.slug = "#{current_user.username}/embed/#{suffix}"
  end

  def assign_embed_page_updates
    @page.assign_attributes(embed_page_params)
    @page.description = default_page_description if @page.description.blank?

    suffix = normalized_slug_suffix
    if suffix.blank?
      @page.errors.add(:slug, I18n.t("models.page.slug_blank"))
      return
    end

    @page.slug = "#{current_user.username}/embed/#{suffix}"
  end

  def default_page_description
    current_user.profile&.summary.presence || current_user.name
  end

  def normalized_slug_suffix
    params.dig(:page, :slug_suffix)
      .to_s
      .strip
      .downcase
      .gsub(/[^a-z0-9\-]/, "-")
      .squeeze("-")
      .gsub(/\A-+|-+\z/, "")
  end

  def embed_page_params
    params.require(:page).permit(:title, :body_html, :description)
  end
end
