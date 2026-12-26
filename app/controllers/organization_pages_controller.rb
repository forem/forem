class OrganizationPagesController < ApplicationController
  include OrganizationAdminScoped
  include OwnedPageManagement
  include EmbedPageEditor

  before_action :set_no_cache_header, only: %i[index new edit]
  before_action :check_pages_feature
  before_action :set_page, only: %i[edit update destroy reorder]
  before_action :validate_reorder_direction, only: :reorder

  def index
    @pages = @organization.ordered_pages.load
    @showcase_page = @pages.first
    @embed_pages = @organization.ordered_embed_pages.load
  end

  def new
    template = params[:kind] == "embed" ? Page::EMBED_HTML_TEMPLATE : "full_within_layout"
    @page = @organization.pages.build(template: template)
    return unless @page.embed_html?

    not_authorized if current_user.limited?
    render_embed_editor
  end

  def edit
    return unless @page.embed_html?

    not_authorized if current_user.limited?
    render_embed_editor
  end

  def create
    if creating_embed_page?
      not_authorized if current_user.limited?
      build_embed_page
      current_user.rate_limiter.consume!(:embed_page_creation)
    else
      build_markdown_page
    end
    return render_page_errors if @page.errors.any?

    if @page.save
      return render_saved_embed if @page.embed_html? && request.format.json?

      flash[:settings_notice] = I18n.t("views.organization_settings.pages.created")
      redirect_to organization_pages_path(@organization.slug)
    else
      render_page_errors
    end
  rescue RateLimitChecker::LimitReached => e
    @page.errors.add(:base, e.message)
    render_page_errors
  end

  def update
    if @page.embed_html?
      not_authorized if current_user.limited?
      assign_embed_page_updates
      current_user.rate_limiter.consume!(:embed_page_update)
    else
      assign_markdown_page_updates
    end
    return render_page_errors if @page.errors.any?

    if @page.save
      Pages::BustCacheWorker.perform_async(@page.slug, @organization.id)
      return render_saved_embed if @page.embed_html? && request.format.json?

      flash[:settings_notice] = I18n.t("views.organization_settings.pages.updated")
      redirect_to organization_pages_path(@organization.slug)
    else
      render_page_errors
    end
  rescue RateLimitChecker::LimitReached => e
    @page.errors.add(:base, e.message)
    render_page_errors
  end

  def destroy
    @page.destroy
    flash[:settings_notice] = I18n.t("views.organization_settings.pages.deleted")
    redirect_to organization_pages_path(@organization.slug)
  end

  def reorder
    reordered = Page.transaction do
      showcase = @organization.ordered_pages.lock.first
      next false unless showcase && reorder_page(params[:direction].to_s)

      update_position(showcase, 0) unless showcase.position.zero?
      true
    end

    if reordered
      Pages::BustCacheWorker.perform_async(@page.slug, @organization.id)
      flash[:settings_notice] = I18n.t("views.organization_settings.pages.reordered")
    end

    redirect_to organization_pages_path(@organization.slug)
  end

  def preview
    not_authorized if params.key?(:body_html) && current_user.limited?
    render_page_preview(source: @organization)
  end

  private

  def embed_editor_options
    {
      owner: @organization, prefix: "org", owner_name: @organization.name,
      slug_prefix: "#{@organization.slug}/embed/",
      index_path: organization_pages_path(@organization.slug),
      new_path: new_organization_page_path(@organization.slug, kind: "embed"),
      edit_path: ->(page) { edit_organization_page_path(@organization.slug, page) },
      update_path: @page.persisted? && update_organization_page_path(@organization.slug, @page),
      preview_path: organization_pages_preview_path(@organization.slug)
    }
  end

  def set_page
    @page = @organization.pages.find(params[:id])
  end

  def check_pages_feature
    not_found unless FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[@organization])
  end

  def build_embed_page
    @page = @organization.pages.build(embed_page_params)
    @page.template = Page::EMBED_HTML_TEMPLATE
    @page.position = 0
    @page.description = default_page_description if @page.description.blank?

    suffix = normalized_slug_suffix
    if suffix.blank?
      @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
      return
    end

    @page.slug = "#{@organization.slug}/embed/#{suffix}"
  end

  def build_markdown_page
    is_first_page = !@organization.ordered_pages.exists?
    @page = @organization.pages.build(markdown_page_params)
    @page.template = "full_within_layout"
    @page.position = (@organization.ordered_pages.maximum(:position) || -1) + 1
    @page.description = default_page_description if @page.description.blank?

    if is_first_page
      @page.slug = "#{@organization.slug}/readme"
      @page.title = I18n.t("views.organizations.showcase") if @page.title.blank?
    else
      suffix = normalized_slug_suffix
      if suffix.blank?
        @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
        return
      end
      @page.slug = "#{@organization.slug}/#{suffix}"
    end
  end

  def assign_embed_page_updates
    @page.assign_attributes(embed_page_params)
    @page.description = default_page_description if @page.description.blank?

    suffix = normalized_slug_suffix
    if suffix.blank?
      @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
      return
    end

    @page.slug = "#{@organization.slug}/embed/#{suffix}"
  end

  def assign_markdown_page_updates
    @page.assign_attributes(markdown_page_params)
    if @page.slug.end_with?("/readme")
      @page.slug = "#{@organization.slug}/readme"
    else
      suffix = normalized_slug_suffix
      if suffix.blank?
        @page.errors.add(:slug, SLUG_REQUIRED_MESSAGE)
        return
      end
      @page.slug = "#{@organization.slug}/#{suffix}"
    end
  end

  def default_page_description
    @organization.summary.presence || @organization.name
  end

  def showcase_page?(page)
    page == @organization.main_page
  end

  def ordered_custom_pages
    @organization.ordered_pages.where.not(id: @organization.main_page.id).lock.to_a
  end
end
