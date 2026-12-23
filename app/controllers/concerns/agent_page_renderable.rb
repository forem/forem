module AgentPageRenderable
  extend ActiveSupport::Concern

  PUBLIC_CONTENT_PARAMS = %w[
    page mode type_of q sort_by sort_direction start end month status category continuation feed_type timeframe tag
  ].freeze
  private_constant :PUBLIC_CONTENT_PARAMS

  included do
    before_action :prepare_public_markdown
    helper_method :public_markdown_alternate
    after_action :render_fallback_agent_page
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

  def prepare_public_markdown
    explicit = request.path_parameters[:format] == "md"
    path = public_content_path
    allowed = Settings::General.public_markdown_enabled && AgentPages::Config.path_allowed?(path)
    if allowed && public_markdown_candidate?
      offer_public_markdown(path, explicit: explicit)
    elsif explicit && !agent_page_request?
      if allowed && user_signed_in? && request.query_parameters.empty?
        redirect_to "#{request.base_url}#{path}"
      else
        head :not_found
      end
      return
    end

    render_agent_page_from_html(path) if markdown_rendition_request?
  end

  def offer_public_markdown(path, explicit:)
    filters = public_markdown_filters.to_query
    query = "?#{filters}" if filters.present?
    @public_agent_url = "#{request.base_url}#{path}#{query}"
    alternate = { "/" => "/index", "/index" => "/index.content" }.fetch(path, path)
    @markdown_alternate_url = "#{request.base_url}#{alternate}.md#{query}"
    agent_page_context.request_public_markdown!(explicit_path: explicit)
  end

  # A `.md` URL or a Markdown-preferring Accept header names a rendition, not a Rails format:
  # `:md` is unregistered, so the action must render (or negotiate) HTML for readers, live
  # agents, previews and fetchers alike before the document is converted.
  def markdown_rendition_request?
    return false unless request.get? || request.head?
    return true if request.path_parameters[:format] == "md"

    request.path_parameters[:format].blank? &&
      AgentPages::MarkdownPreference.preferred?(request.headers["Accept"], existing: request.format)
  end

  def render_agent_page_from_html(path)
    return unless agent_page_request?

    @public_agent_url ||= "#{request.base_url}#{path}"
    request.format = :html
    self.formats = [:html]
  end

  def public_content_path
    path = request.path.sub(%r{/+\z}, "")
    return "/" if path.empty? || path == "/index.md"
    return "/index" if path == "/index.content.md"

    path.delete_suffix(".md")
  end

  def public_markdown_filters
    request.query_parameters.slice(*PUBLIC_CONTENT_PARAMS)
  end

  def public_markdown_candidate?
    return false unless request.get? || request.head?
    return false if api_action? || sign_in_page? || user_signed_in? || request.authorization.present?
    return false unless Settings::UserExperience.public && request.path_parameters[:format].to_s.in?(["", "md"])
    return false if params[:view].present? || (request.path_parameters.keys & %i[token secret]).any?

    request.query_parameters.keys.all? { |key| PUBLIC_CONTENT_PARAMS.include?(key) || key.start_with?("utm_") }
  end

  def sign_in_page?
    devise_controller? || controller_path == "magic_links"
  end

  def public_markdown_alternate
    return unless @markdown_alternate_url && response.status == 200

    @public_markdown_layout = true
    @markdown_alternate_url
  end

  def link_markdown_alternate
    response.headers["X-Forem-Public-Markdown"] = "1"
    alternate = %(<#{@markdown_alternate_url}>; rel="alternate"; type="text/markdown")
    response.headers["Link"] = [response.headers["Link"], alternate].compact_blank.join(", ")
  end

  def render_agent_page(document)
    @agent_page_rendered = true
    unset_cache_control_headers

    ad_unit = resolve_agent_ad_unit(document)
    body = render_agent_document_body(document, ad_unit: ad_unit)
    apply_agent_response_headers(document: document, ad_unit: ad_unit)

    render plain: body, content_type: agent_page_context.wire_content_type, status: :ok
    record_agent_page_view(document)
  end

  def render_fallback_agent_page
    return if @agent_page_rendered
    return unless response.status == 200
    return vary_negotiated_response unless response.media_type == "text/html"

    vary_on_accept if @public_markdown_layout
    return link_markdown_alternate if @public_markdown_layout && !agent_page_request?
    return decline_markdown_fragment if agent_page_context.mode == :reader && !@public_markdown_layout

    return unless agent_page_request?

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
    record_agent_page_view(document)
  end

  def record_agent_page_view(document)
    AgentPages::PageViewRecorder.call(
      document: document,
      context: agent_page_context,
      viewable: PageViewTarget.for(self),
    )
  end

  # A URL that serves HTML to browsers and another type by Accept must say so, or the edge can
  # store the negotiated response beside the browser HTML and serve it to browsers. This holds
  # whether or not public Markdown is enabled, since HTML cached while it was on outlives the switch.
  def vary_negotiated_response
    return unless request.get? || request.head?
    return if api_action? || request.format.html?
    return if request.path_parameters[:format].present? || request.query_parameters["format"].present?

    vary_on_accept
  end

  # Rails adds `Vary: Accept` itself when it negotiates from a non-browser Accept header.
  def vary_on_accept
    return if response.headers["Vary"].to_s.match?(/(?:\A|,)\s*Accept\s*(?:,|\z)/i)

    add_vary_header("Accept")
  end

  # Partials rendered without the application layout are not documents. Under a `.md` URL they
  # would otherwise be served, and edge cached, as raw HTML.
  def decline_markdown_fragment
    return unless request.path_parameters[:format] == "md"

    unset_cache_control_headers
    response.cache_control.replace(no_store: true)
    response.headers["Surrogate-Control"] = "no-store"
    response.status = :not_found
    response.body = ""
  end

  def resolve_agent_ad_unit(document)
    return unless agent_page_context.billboards_allowed?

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

    vary_on_accept if @public_agent_url && !@public_markdown_layout
    add_vary_header("X-Forem-Agent-Variant")

    ad_unit&.headers&.each do |header_name, header_value|
      response.headers[header_name] = header_value if header_value.present?
    end
  end
end
