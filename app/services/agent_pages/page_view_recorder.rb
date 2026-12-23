module AgentPages
  # Records a page served to a reader that runs no JavaScript in the systems baseTracking.js
  # reports to: Forem's page views (with the same 1 in 10 sampling) and Google Analytics 4.
  class PageViewRecorder
    SAMPLE_SIZE = PageViewsController::VISITOR_IMPRESSIONS_AGGREGATE_COUNTS_FOR_NUMBER_OF_VIEWS
    SESSION_SECONDS = Ga::FallbackPayload::SESSION_DURATION.to_i

    def self.call(document:, context:, viewable: nil)
      new(document: document, context: context, viewable: viewable).call
    end

    def initialize(document:, context:, viewable: nil)
      @document = document
      @context = context
      @viewable = viewable
    end

    def call
      return unless @context.count_page_view?

      record_page_view
      record_analytics_event
    rescue StandardError => e
      Rails.logger.warn("[AgentPages::PageViewRecorder] Page view tracking failed: #{e.class}: #{e.message}")
    end

    private

    def request
      @context.request
    end

    def record_page_view
      target = page_view_target
      return if target.blank? || !rand(SAMPLE_SIZE).zero?

      Articles::UpdatePageViewsWorker.perform_async(
        target.merge(
          "referrer" => request.referer,
          "user_agent" => request.user_agent,
          "region" => request.headers["HTTP_FASTLY_CLIENT_GEO_REGION"].presence || @context.geolocation,
          "counts_for_number_of_views" => SAMPLE_SIZE,
        ),
      )
    end

    def page_view_target
      return { "article_id" => @document.article.id } if @document.article_placement?
      return unless PageViewsController::ALLOWED_VIEWABLE_TYPES.include?(@viewable&.class&.name)

      { "viewable_type" => @viewable.class.name, "viewable_id" => @viewable.id }
    end

    def record_analytics_event
      return if Settings::General.ga_analytics_4_id.blank? || Settings::General.ga_api_secret.blank?
      return if cookie_consent_required?

      event_params, options = Ga::FallbackPayload.build(
        raw_fields: {
          "page_title" => @document.title,
          "page_location" => @document.canonical_url,
          "referrer" => request.referer
        },
        session_id: Time.current.to_i / SESSION_SECONDS * SESSION_SECONDS,
        base_app_url: site_url,
        request_user_agent: request.user_agent,
        geo_header: @context.geolocation,
        subforem_id: RequestStore.store[:subforem_id],
      )
      Ga::TrackEventWorker.perform_async(
        client_id, event_params.merge("content_format" => @context.format_name), options
      )
    end

    # Matches ApplicationHelper#app_url, so links within a custom domain or subforem aren't
    # reported as external referrers.
    def site_url
      custom_org = request.env["forem.custom_domain_org"]
      URL.url(nil, custom_org ? custom_org.custom_domain : RequestStore.store[:subforem_domain])
    end

    # These readers can't answer the cookie banner, so where signed-out visitors must, send nothing.
    def cookie_consent_required?
      [Settings::General.cookie_banner_user_context, Settings::General.coolie_banner_platform_context].exclude?("off")
    end

    # Groups a client's requests within a day without cookies. The digest is keyed and changes
    # daily, so it neither exposes the IP address nor follows a client across days.
    def client_id
      day = Time.current.utc.beginning_of_day.to_i
      digest = OpenSSL::HMAC.hexdigest(
        "SHA256", Rails.application.secret_key_base, "#{day}|#{@context.client_ip}|#{request.user_agent}"
      )
      "#{digest.first(8).to_i(16)}.#{day}"
    end
  end
end
