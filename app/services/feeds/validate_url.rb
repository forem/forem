module Feeds
  class ValidateUrl
    class ResponseTooLargeError < StandardError; end
    private_constant :ResponseTooLargeError

    NETWORK_ERRORS = [
      SocketError,
      Net::OpenTimeout,
      Net::ReadTimeout,
      Timeout::Error,
      OpenSSL::SSL::SSLError,
      Errno::ECONNREFUSED,
      Errno::EHOSTUNREACH,
      Errno::ECONNRESET,
      URI::InvalidURIError,
      HTTParty::Error,
    ].freeze

    def self.call(feed_url)
      new(feed_url).call
    end

    def initialize(feed_url)
      @feed_url = feed_url.to_s.strip
    end

    def call
      return false if feed_url.blank?

      body = fetch_feed_body
      Feeds::ParseXml.call(body)

      true
    rescue Feedjira::NoParserAvailable, Feeds::ParseXml::UnsafeXmlError, ResponseTooLargeError
      false
    rescue *NETWORK_ERRORS => e
      Rails.logger.warn("Feeds::ValidateUrl network error for #{feed_url}: #{e.class} - #{e.message}")
      raise StandardError, I18n.t("feeds.validate_url.network_error")
    end

    private

    attr_reader :feed_url

    def fetch_feed_body
      body = +""
      streamed = false

      response = SafeHttp.get(
        feed_url,
        timeout: 20,
        stream_body: true,
        headers: { "User-Agent" => Feeds::Import::FEED_USER_AGENT },
      ) do |fragment|
        streamed = true
        next if fragment.respond_to?(:code) && !(200..299).cover?(fragment.code)

        body << fragment.to_s
        raise ResponseTooLargeError if body.bytesize > Feeds::Import::MAX_XML_SIZE
      end

      raise StandardError, http_error_message(response.code) unless response.success?

      unless streamed
        body = response.body.to_s
        raise ResponseTooLargeError if body.bytesize > Feeds::Import::MAX_XML_SIZE
      end

      body
    end

    def http_error_message(code)
      case code
      when 401, 403, 429
        I18n.t("feeds.validate_url.bot_protection")
      when 404
        I18n.t("feeds.validate_url.not_found")
      when 500
        I18n.t("feeds.validate_url.server_error")
      else
        I18n.t("feeds.validate_url.status_error", code: code)
      end
    end
  end
end
