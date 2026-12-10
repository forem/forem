require "json"
require "net/http"
require "uri"

module Ga
  class TrackingService
    ENDPOINT_URL = "https://www.google-analytics.com/mp/collect".freeze
    OPEN_TIMEOUT = 5
    READ_TIMEOUT = 5
    WRITE_TIMEOUT = 5

    def initialize(measurement_id, api_secret, client_id, user_id: nil, user_agent: nil, user_location: nil)
      @measurement_id = measurement_id
      @api_secret = api_secret
      @client_id = client_id
      @user_id = user_id
      @user_agent = user_agent
      @user_location = user_location
    end

    def track_event(event_name, params = {}) # rubocop:disable Style/OptionHash
      uri = build_uri
      request = Net::HTTP::Post.new(uri)
      request["Content-Type"] = "application/json"
      request.body = build_payload(event_name, params).to_json

      Net::HTTP.start(
        uri.host,
        uri.port,
        use_ssl: uri.scheme == "https",
        open_timeout: OPEN_TIMEOUT,
        read_timeout: READ_TIMEOUT,
        write_timeout: WRITE_TIMEOUT,
      ) do |http|
        http.request(request)
      end
    end

    def build_payload(event_name, params = {}) # rubocop:disable Style/OptionHash
      payload = {
        client_id: @client_id.to_s,
        events: [
          {
            name: event_name.to_s,
            params: sanitize_params(params)
          },
        ]
      }
      payload[:user_id] = @user_id.to_s if @user_id.present?
      payload[:user_agent] = @user_agent.to_s if @user_agent.present?

      location = sanitize_user_location(@user_location)
      payload[:user_location] = location if location

      payload
    end

    private

    def build_uri
      uri = URI.parse(ENDPOINT_URL)
      uri.query = URI.encode_www_form(
        measurement_id: @measurement_id,
        api_secret: @api_secret,
      )
      uri
    end

    def sanitize_params(params)
      return {} unless params.is_a?(Hash)

      params.each_with_object({}) do |(key, value), cleaned|
        next if value.nil?
        next if value.is_a?(String) && value.empty?

        cleaned[key.to_s] = value
      end
    end

    def sanitize_user_location(location)
      return FallbackPayload.parse_user_location(location) if location.is_a?(String)
      return unless location.is_a?(Hash)

      country_id = location["country_id"] || location[:country_id]
      return unless country_id.is_a?(String) && /\A[A-Z]{2}\z/.match?(country_id)

      sanitized = { "country_id" => country_id }
      region_id = location["region_id"] || location[:region_id]
      if region_id.is_a?(String) && /\A[A-Z]{2}-[A-Z0-9]{1,3}\z/.match?(region_id)
        sanitized["region_id"] = region_id
      end
      sanitized
    end
  end
end
