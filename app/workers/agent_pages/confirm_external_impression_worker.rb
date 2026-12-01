module AgentPages
  # Asynchronously confirms delivered external agent ad impression IDs to the
  # configured vendor-agnostic confirmation endpoint (`agent_pages_external_confirm_url`),
  # keeping confirmation traffic completely off the request hot path.
  class ConfirmExternalImpressionWorker
    include Sidekiq::Job

    class RetryableConfirmationError < StandardError; end

    sidekiq_options queue: :low_priority, retry: 3

    CONFIRM_TIMEOUT_SECONDS = 3.0
    TRANSIENT_HTTP_STATUSES = [408, 425, 429].freeze

    def perform(impression_id)
      return if impression_id.blank?

      confirm_url = Config.external_confirm_url
      return if confirm_url.blank? || !confirm_url.start_with?("https://")

      headers = {
        "Content-Type" => "application/json",
        "Accept" => "application/json",
        "User-Agent" => "ForemAgentPages/1.0"
      }
      if Config.external_api_key.present?
        headers[Config.external_api_auth_header] = Config.external_api_key
      end

      response = SafeHttp.post(
        confirm_url,
        headers: headers,
        body: { impression_ids: [impression_id.to_s] }.to_json,
        open_timeout: CONFIRM_TIMEOUT_SECONDS,
        read_timeout: CONFIRM_TIMEOUT_SECONDS,
        timeout: CONFIRM_TIMEOUT_SECONDS,
        validate_url: ->(url) { url.start_with?("https://") },
      )

      code = response.code.to_i
      return if code.between?(200, 299)

      message = "[AgentPages::ConfirmExternalImpressionWorker] Non-2xx status=#{code} for impression=#{impression_id}"
      Rails.logger.warn(message)
      raise RetryableConfirmationError, message if transient_status?(code)
    rescue SafeHttp::BlockedUrlError, SafeHttp::TooManyRedirectsError => e
      Rails.logger.warn("[AgentPages::ConfirmExternalImpressionWorker] Blocked/redirect error: #{e.message}")
    end

    private

    def transient_status?(code)
      TRANSIENT_HTTP_STATUSES.include?(code) || code.between?(500, 599)
    end
  end
end
