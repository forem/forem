class PagesController < ApplicationController
  prepend_before_action -> { Settings::Base.bypass_memory_cache_for_request! }, only: :robots

  # No authorization required for entirely public controller
  before_action :set_cache_control_headers, only: %i[show badge bounty faq robots llms openapi]

  def show
    params[:slug] = combined_fragmented_slug if params[:slug_0].present?
    @page = proper_page_by_slug
    set_surrogate_key_header "show-page-#{params[:slug]}", "show-page-#{@page.slug}", @page.organization&.record_key

    redirect_page_if_different_subforem
    return if performed?

    not_found_conditions
    return if performed?

    return redirect_configured_page if @page.redirect_to_url.present?

    case @page.template
    when "txt"
      render plain: @page.processed_html, content_type: "text/plain"
    when "json"
      render json: @page.body_json
    when "css"
      render plain: @page.body_css, content_type: "text/css"
    else
      if agent_page_request?
        render_agent_page(AgentPages::Builders::PageBuilder.build(page: @page, canonical_url: canonical_agent_url))
      end
    end
  end

  def about
    @page = Page.from_subforem.find_by(slug: "about")
    render_configured_page
    set_surrogate_key_header "about_page"
  end

  def about_listings
    @page = Page.find_by(slug: "about-listings")
    render_configured_page
    set_surrogate_key_header "about_listings_page"
  end

  def badge
    render layout: false
    set_surrogate_key_header "badge_page"
  end

  def bounty
    @page = Page.find_by(slug: "security")
    render_configured_page
    set_surrogate_key_header "bounty_page", "show-page-security"
  end

  def code_of_conduct
    @page = Page.find_by(slug: "code-of-conduct")
    render_configured_page
    set_surrogate_key_header "code_of_conduct_page"
  end

  def community_moderation
    @page = Page.find_by(slug: "community-moderation")
    render_configured_page
    set_surrogate_key_header "community_moderation_page"
  end

  def contact
    @page = Page.find_by(slug: "contact")
    render_configured_page
    set_surrogate_key_header "contact"
  end

  def faq
    @page = Page.find_by(slug: "faq")
    render_configured_page
    set_surrogate_key_header "faq_page", "show-page-faq"
  end

  def post_a_job
    @page = Page.find_by(slug: "post-a-job")
    render_configured_page
    set_surrogate_key_header "post_a_job_page"
  end

  def privacy
    @page = Page.find_by(slug: "privacy")
    render_configured_page
    set_surrogate_key_header "privacy_page"
  end

  def tag_moderation
    @page = Page.find_by(slug: "tag-moderation")
    render_configured_page
    set_surrogate_key_header "tag_moderation_page"
  end

  def terms
    @page = Page.find_by(slug: "terms")
    render_configured_page
    set_surrogate_key_header "terms_page"
  end

  def report_abuse
    reported_url =
      valid_utf8_string(params[:reported_url]) ||
      valid_utf8_string(params[:url]) ||
      valid_utf8_string(request.referer)
    @feedback_message = FeedbackMessage.new(
      reported_url: billboard_abuse_url || reported_url&.chomp("?i=i"),
    )
    render "pages/report_abuse"
  end

  def robots
    # dynamically-generated static page
    @content_signal = robots_content_signal unless custom_domain_org
    respond_to :text
    set_surrogate_key_header "robots_page"
  end

  def llms
    # Machine-readable guidance for AI agents and other automated clients.
    # Served at /llms.txt, mirroring the robots.txt convention.
    Settings::Base.bypass_memory_cache_for_request!
    custom_domain_org
    respond_to :text
    set_surrogate_key_header "llms_page"
  end

  def openapi
    # The generated OpenAPI description of the public API. Served over HTTP so that
    # automated clients can discover the contract instead of guessing at it.
    spec = Rails.root.join("swagger/v1/api_v1.json")
    return not_found unless spec.exist?

    set_surrogate_key_header "openapi_spec"
    render plain: spec.read, content_type: "application/json"
  end

  def welcome
    article = Article.cached_admin_published_with("welcome", subforem_id: RequestStore.store[:subforem_id])
    article ||= Article.cached_admin_published_with("welcome")
    redirect_daily_thread_request(article)
  end

  def challenge
    article = Article.cached_admin_published_with("welcome", subforem_id: RequestStore.store[:subforem_id])
    article ||= Article.cached_admin_published_with("welcome")
    redirect_daily_thread_request(Article.cached_admin_published_with("challenge"))
  end

  def checkin
    daily_thread =
      Article
        .published
        .where(user: User.find_by(username: "codenewbiestaff"))
        .order("articles.published_at" => :desc)
        .first

    redirect_daily_thread_request(daily_thread)
  end

  private

  def render_configured_page
    return unless @page
    return redirect_configured_page if @page.redirect_to_url.present?

    render :show
  end

  def redirect_configured_page
    url = @page.redirect_to_url
    redirect_to url, status: :moved_permanently, allow_other_host: url.start_with?("http://", "https://")
  end

  def robots_content_signal
    return unless Settings::UserExperience.public

    domain = Settings::General.app_domain
    defaults = Rails.configuration.x.robots_content_signals[domain] if request.host.in?([domain, "www.#{domain}"])
    %w[search ai-input ai-train].filter_map do |signal|
      value = ApplicationConfig["ROBOTS_CONTENT_SIGNAL_#{signal.upcase.tr('-', '_')}"]
      value ||= defaults&.[](signal)
      "#{signal}=#{value}" if value.in?(%w[yes no])
    end.join(", ")
  end

  def proper_page_by_slug
    subforem_pages = Page.from_subforem
    # When subforem filtering is off, the scoped lookup is the same query as the fallback,
    # so a missing slug would otherwise hit the database twice before raising.
    return Page.find_by!(slug: params[:slug]) if subforem_pages.where_clause.empty?

    subforem_pages.find_by(slug: params[:slug]) || Page.find_by!(slug: params[:slug])
  end

  def redirect_daily_thread_request(daily_thread)
    if daily_thread
      redirect_to(Addressable::URI.parse(daily_thread.path).path)
    else
      redirect_to(notifications_path)
    end
  end

  def not_found_conditions
    not_found if @page.embed_html?
    not_found if @page.event_id.present?
    if FeatureFlag.exist?(@page.feature_flag_name)
      unset_cache_control_headers
      response.headers["Cache-Control"] = "private, no-store"
      return render_private_not_found unless FeatureFlag.accessible?(@page.feature_flag_name, current_user)
    end
    not_found if params[:format] == "txt" && @page.template != "txt"
  end

  def combined_fragmented_slug
    (0..5).filter_map { |i| params["slug_#{i}"] }.join("/")
  end

  def billboard_abuse_url
    billboard_id = valid_utf8_string(params[:billboard])
    admin_billboard_path(billboard_id) if billboard_id
  rescue ActionController::UrlGenerationError
    nil
  end

  def valid_utf8_string(value)
    return unless value.is_a?(String)

    utf8 = value.encoding == Encoding::UTF_8 ? value : value.dup.force_encoding(Encoding::UTF_8)
    return unless utf8.valid_encoding?

    utf8.presence
  end
end
