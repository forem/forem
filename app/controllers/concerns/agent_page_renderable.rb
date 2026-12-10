module AgentPageRenderable
  extend ActiveSupport::Concern

  included do
    after_action :render_fallback_agent_page
    after_action :link_markdown_alternate, if: -> { @markdown_alternate_url.present? }
  end

  private

  def agent_page_context
    @agent_page_context ||= AgentPages::RequestContext.from_request(request, params)
  end

  def agent_page_request?
    return false if api_action?
    return false if self.class.module_parent.to_s == "Admin"
    return false if devise_controller?
    return false unless agent_page_context.active?
    return false if !Settings::UserExperience.public && !user_signed_in?

    true
  end

  def canonical_agent_url
    @public_agent_url || "#{request.base_url}#{request.path}"
  end

  def discoverable_agent_page_request?
    format = request.path_parameters[:format].to_s
    return agent_page_request? unless format.in?(["", "md"]) && Settings::UserExperience.public
    return agent_page_request? if params[:view].present? || params[:preview].present?

    path = request.path == "/index.md" ? "" : request.path.delete_suffix(".md").delete_suffix("/")
    return agent_page_request? unless AgentPages::Config.path_allowed?(path.presence || "/")

    pagination = request.query_parameters.slice("page", "mode").to_query
    query = "?#{pagination}" if pagination.present?
    @public_agent_url = "#{request.base_url}#{path.presence || '/'}#{query}"
    agent_page_context.request_public_markdown!(explicit_path: format == "md")
    add_vary_header("Accept")
    return true if agent_page_request?

    @markdown_alternate_url = "#{request.base_url}#{path.presence || '/index'}.md#{query}"
    false
  end

  def link_markdown_alternate
    return unless response.status == 200 && response.media_type == "text/html"

    alternate = %(<#{@markdown_alternate_url}>; rel="alternate"; type="text/markdown")
    response.headers["Link"] = [response.headers["Link"], alternate].compact_blank.join(", ")
  end

  def render_agent_page(document)
    @agent_page_rendered = true
    unset_cache_control_headers

    ad_unit = resolve_agent_ad_unit(document) unless agent_page_context.mode == :reader
    body = render_agent_document_body(document, ad_unit: ad_unit)
    apply_agent_response_headers(document: document, ad_unit: ad_unit)

    render plain: body, content_type: agent_page_context.wire_content_type, status: :ok
  end

  def render_fallback_agent_page
    return if @agent_page_rendered
    return unless agent_page_request?
    return unless response.status == 200 && response.media_type == "text/html"

    html = response.body
    return if html.blank?

    @agent_page_rendered = true
    unset_cache_control_headers

    document = AgentPages::Builders::HtmlFallbackBuilder.build(
      html: html,
      canonical_url: canonical_agent_url,
    )
    ad_unit = resolve_agent_ad_unit(document)
    body = render_agent_document_body(document, ad_unit: ad_unit)

    apply_agent_response_headers(document: document, ad_unit: ad_unit)
    response.content_type = agent_page_context.wire_content_type
    response.body = body
  end

  def resolve_agent_ad_unit(document)
    preview = agent_page_context.preview?
    admin_viewer = preview && user_signed_in? && current_user&.any_admin? == true
    AgentPages::AdResolver.call(
      document: document,
      context: agent_page_context,
      test_billboard_id: preview ? params[:bb_test_id] : nil,
      test_placement_area: preview ? params[:bb_test_placement_area] : nil,
      admin_viewer: admin_viewer,
    )
  end

  def render_agent_document_body(document, ad_unit:)
    if agent_page_context.html?
      AgentPages::SlimHtmlRenderer.render(document, ad_unit: ad_unit, preview: agent_page_context.preview?)
    else
      AgentPages::MarkdownRenderer.render(document, ad_unit: ad_unit)
    end
  end

  def apply_agent_response_headers(document:, ad_unit:)
    request.session_options[:skip] = true unless agent_page_context.preview? && user_signed_in?

    response.headers["Cache-Control"] = "private, no-store"
    response.headers["Surrogate-Control"] = "no-store"
    response.headers["X-Accel-Expires"] = "0"
    response.headers["X-Forem-Agent-Page"] = "1"
    response.headers["X-Forem-Agent-Mode"] = agent_page_context.mode.to_s
    response.headers["X-Forem-Agent-Format"] = agent_page_context.format_name
    if agent_page_context.agent_token.present?
      response.headers["X-Forem-Agent-Token"] = agent_page_context.agent_token
    end

    if agent_page_context.preview?
      response.headers["X-Forem-Agent-Preview"] = "1"
      response.headers["X-Robots-Tag"] = "noindex, nofollow"
    end

    if agent_page_context.wire_content_type != agent_page_context.canonical_content_type
      response.headers["X-Forem-Agent-Content-Type"] = agent_page_context.canonical_content_type
    end

    if document.canonical_url.present?
      response.headers["Link"] = %(<#{document.canonical_url}>; rel="canonical")
    end

    add_vary_header("X-Forem-Agent-Variant")

    ad_unit&.headers&.each do |header_name, header_value|
      response.headers[header_name] = header_value if header_value.present?
    end
  end
end
