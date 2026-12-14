class GaEventsController < ApplicationMetalController
  include ApplicationHelper
  include ActionController::Head
  include ActionController::Rescue

  rescue_from ActionDispatch::Http::Parameters::ParseError do
    head :bad_request, content_type: "text/plain"
  end

  # No authorization required for entirely public controller

  # Fallback GA4 Measurement Protocol recorder when client-side gtag.js fails or is blocked.

  def create
    if Settings::General.ga_analytics_4_id.present? && Settings::General.ga_api_secret.present?
      raw_post = request.raw_post
      user_id = session_current_user_id
      base_app_url = app_url
      raw_fields = ForemNative.extract_ga_event_params(raw_post, base_app_url, user_id)
      if raw_fields == :invalid
        return head :bad_request
      elsif raw_fields.nil?
        json = JSON.parse(raw_post)
        return head :bad_request unless json.is_a?(Hash)

        raw_fields = event_params(json, user_id).stringify_keys
      end

      enqueue_ga_fallback_event(raw_fields, base_app_url, user_id)
    end
    self.status = 200
    self.content_type = "text/plain"
    self.response_body = ""
  rescue JSON::ParserError
    head :bad_request
  end

  private

  def enqueue_ga_fallback_event(raw_fields, base_app_url, user_id)
    request_ua = request.env["HTTP_USER_AGENT"]
    return if Ga::FallbackPayload.bot_user_agent?(raw_fields["user_agent"].presence || request_ua)

    client_id = Ga::FallbackPayload.resolve_client_id(cookies)
    session_id = Ga::FallbackPayload.resolve_session_id(cookies)
    geo_header = request.env["HTTP_X_CLIENT_GEO"].presence || request.env["HTTP_X_CACHEABLE_CLIENT_GEO"].presence
    event_hash, options = Ga::FallbackPayload.build(
      raw_fields: raw_fields,
      session_id: session_id,
      base_app_url: base_app_url,
      user_id: user_id,
      request_user_agent: request_ua,
      geo_header: geo_header,
      subforem_id: RequestStore.store[:subforem_id],
    )
    # The Google Analytics round-trip doesn't affect the (empty) response, so send it from a job.
    Ga::TrackEventWorker.perform_async(client_id, event_hash, options)
  end

  def event_params(json, user_id)
    referrer = json["referrer"]
    {
      page_title: json["document_title"],
      page_location: json["document_path"],
      page_path: json["path"],
      user_id: user_id,
      user_language: json["user_language"],
      referrer: referrer.is_a?(String) && !referrer.start_with?(app_url) ? referrer : nil,
      user_agent: json["user_agent"],
      screen_resolution: json["screen_resolution"]
    }
  end
end
