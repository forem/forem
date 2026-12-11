module BillboardPreview
  extend ActiveSupport::Concern

  included do
    # rubocop:disable Rails/LexicallyScopedActionFilter
    before_action :prevent_preview_caching, only: :preview
    # rubocop:enable Rails/LexicallyScopedActionFilter
  end

  private

  def prevent_preview_caching
    unset_cache_control_headers
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["Surrogate-Control"] = "no-store"
  end

  def build_billboard_preview(user)
    source = params[:billboard].is_a?(ActionController::Parameters) ? params[:billboard] : params
    attributes = source.permit(:id, :body_markdown, :minimized_body_markdown, :placement_area, :render_mode, :template,
                               :type_of, :organization_id, :custom_display_label, :color, :isolate_content,
                               :special_behavior, :dismissal_sku, :browser_context, :page_id)
    attributes[:id] ||= params.permit(:id)[:id]
    attributes[:id] = request.path_parameters[:id] if request.path_parameters[:id]
    Billboards::BuildPreview.call(attributes, user: user)
  end

  def billboard_preview_partial(billboard)
    embedded = Billboard::EMBEDDED_PLACEMENTS.include?(billboard.placement_area)
    context = embedded ? BillboardEvent::CONTEXT_TYPE_EMBED : BillboardEvent::CONTEXT_TYPE_ARTICLE
    { partial: "shared/billboard", formats: [:html], layout: false,
      locals: { billboard: billboard, data_context_type: context } }
  end
end
