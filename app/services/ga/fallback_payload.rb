module Ga
  class FallbackPayload
    CLIENT_ID_FORMAT = /\A\d+\.\d+\z/
    SESSION_ID_FORMAT = /\A\d+\z/
    GEO_FORMAT = /\A([A-Z]{2})(?:-([A-Z0-9]{1,3}))?\z/
    HTTP_URL_PREFIX = %r{\Ahttps?://}i
    # Kept in parity with app/javascript/utilities/isBot.js
    BOT_USER_AGENT_REGEX = /
      bot|crawl|spider|google|baidu|bing|msn|duckduckbot|teoma|slurp|
      yandex|chatgpt|anthropic|cohere-ai|facebookexternalhit
    /ix
    # Human device names that contain "bot" (e.g. CUBOT Android phones).
    # Non-alphanumeric delimiters instead of \b so "CUBOT_X" models match too.
    HUMAN_DEVICE_TOKENS = /(^|[^a-z0-9])cubot(?=[^a-z0-9]|$)/i
    ENGAGEMENT_TIME_MSEC = 100
    CLIENT_ID_DURATION = 1.year
    SESSION_DURATION = 30.minutes
    MAX_CUSTOM_PARAM_LENGTH = 100

    class << self
      def resolve_client_id(cookies)
        existing = cookies[:client_id].to_s
        client_id = CLIENT_ID_FORMAT.match?(existing) ? existing : generate_client_id
        cookies[:client_id] = { value: client_id, expires: CLIENT_ID_DURATION.from_now }
        client_id
      end

      def resolve_session_id(cookies)
        existing = cookies[:ga_session_id].to_s
        session_id = SESSION_ID_FORMAT.match?(existing) ? existing : Time.now.to_i.to_s
        cookies[:ga_session_id] = { value: session_id, expires: SESSION_DURATION.from_now }
        session_id
      end

      def bot_user_agent?(user_agent)
        user_agent.present? && BOT_USER_AGENT_REGEX.match?(user_agent.to_s.gsub(HUMAN_DEVICE_TOKENS, '\1'))
      end

      def parse_user_location(geo_header)
        match = GEO_FORMAT.match(geo_header.to_s.strip.upcase)
        return unless match

        location = { "country_id" => match[1] }
        location["region_id"] = "#{match[1]}-#{match[2]}" if match[2]
        location
      end

      def normalize_page_location(raw_location, fallback_path, base_app_url)
        candidate = raw_location.presence || fallback_path.presence
        return unless candidate.is_a?(String)

        stripped = candidate.strip
        return if stripped.empty?
        return stripped if HTTP_URL_PREFIX.match?(stripped)

        base = base_app_url.to_s.chomp("/")
        return stripped if base.empty?

        path = stripped.start_with?("/") ? stripped : "/#{stripped}"
        "#{base}#{path}"
      end

      def build(raw_fields:, session_id:, base_app_url:, user_id: nil, request_user_agent: nil,
                geo_header: nil, subforem_id: nil)
        event_params = build_event_params(raw_fields, session_id, base_app_url)
        options = build_options(raw_fields, user_id, request_user_agent, geo_header, subforem_id)
        [event_params, options]
      end

      private

      def generate_client_id
        "#{SecureRandom.random_number(1..2_147_483_647)}.#{Time.now.to_i}"
      end

      def build_event_params(raw_fields, session_id, base_app_url)
        params = {
          "session_id" => session_id.to_s,
          "engagement_time_msec" => ENGAGEMENT_TIME_MSEC
        }

        page_title = present_string(raw_fields["page_title"])
        params["page_title"] = page_title if page_title

        page_location = normalize_page_location(raw_fields["page_location"], raw_fields["page_path"], base_app_url)
        params["page_location"] = page_location if page_location

        referrer = external_referrer(raw_fields["referrer"], base_app_url)
        params["page_referrer"] = referrer if referrer

        language = present_string(raw_fields["user_language"], max_length: MAX_CUSTOM_PARAM_LENGTH)
        params["language"] = language if language

        screen_resolution = present_string(raw_fields["screen_resolution"], max_length: MAX_CUSTOM_PARAM_LENGTH)
        params["screen_resolution"] = screen_resolution if screen_resolution

        params
      end

      def build_options(raw_fields, user_id, request_user_agent, geo_header, subforem_id)
        options = {}
        options["user_id"] = user_id.to_s if user_id.present?

        user_agent = present_string(raw_fields["user_agent"]) || present_string(request_user_agent)
        options["user_agent"] = user_agent if user_agent

        user_location = parse_user_location(geo_header)
        options["user_location"] = user_location if user_location

        options["subforem_id"] = subforem_id if subforem_id.present?
        options
      end

      def external_referrer(referrer, base_app_url)
        ref = present_string(referrer)
        return unless ref

        base = base_app_url.to_s
        return if base.present? && ref.start_with?(base)

        ref
      end

      def present_string(value, max_length: nil)
        return unless value.is_a?(String)

        trimmed = value.strip
        return if trimmed.empty?

        max_length ? trimmed[0, max_length] : trimmed
      end
    end
  end
end
