require "net/http"
require "ipaddr"

module UnifiedEmbed
  class Tag < LiquidTagBase
    MAX_REDIRECTION_COUNT = 3
    MINIMAL_ALLOWLIST = [LinkTag].freeze
    SKIP_VALIDATION_HOSTS = %w[
      twitter.com www.twitter.com mobile.twitter.com x.com www.x.com mobile.x.com bsky.app
    ].freeze

    # Additional blocked ranges beyond what Ruby's IPAddr#private?, #loopback?,
    # and #link_local? cover. Hoisted to frozen constants to avoid allocating
    # new IPAddr objects on every call to blocked_ip?.
    BLOCKED_UNSPECIFIED_RANGE = IPAddr.new("0.0.0.0/8").freeze        # wildcard / unspecified IPv4
    BLOCKED_CGNAT_RANGE       = IPAddr.new("100.64.0.0/10").freeze    # Carrier-Grade NAT (RFC 6598)
    BLOCKED_IPV4_MAPPED_RANGE = IPAddr.new("::ffff:0:0/96").freeze    # IPv4-mapped IPv6
    BLOCKED_IPV4_COMPAT_RANGE = IPAddr.new("::/96").freeze            # IPv4-compatible IPv6 (deprecated RFC 4291)
    BLOCKED_IPV6_UNSPECIFIED  = IPAddr.new("::/128").freeze           # IPv6 unspecified address (::)
    BLOCKED_IPV6_ULA_RANGE    = IPAddr.new("fc00::/7").freeze         # IPv6 unique-local

    BLOCKED_RANGES = [
      BLOCKED_UNSPECIFIED_RANGE,
      BLOCKED_CGNAT_RANGE,
      BLOCKED_IPV4_MAPPED_RANGE,
      BLOCKED_IPV4_COMPAT_RANGE,
      BLOCKED_IPV6_UNSPECIFIED,
      BLOCKED_IPV6_ULA_RANGE,
    ].freeze

    def self.new(tag_name, input, parse_context)
      url, minimal_mode, extra_options = parse_embed_input(input)
      handler_before_validation = UnifiedEmbed::Registry.find_handler_for(link: url)

      begin
        validated_link = resolve_validated_link(url, handler_before_validation)
        klass = resolve_embed_klass(validated_link, minimal_mode, handler_before_validation)
        tag_input = build_tag_input(klass, validated_link, extra_options)

        klass.__send__(:new, tag_name, tag_input, parse_context)
      rescue SocketError, Timeout::Error, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, OpenSSL::SSL::SSLError => e
        Rails.logger.warn("[UnifiedEmbed::Tag] Network/SSL error during validation for '#{url}': #{e.class} - #{e.message}")
        FallbackTag.__send__(:new, tag_name, url, parse_context)
      end
    end

    def self.parse_embed_input(input)
      stripped_input = CGI.unescape_html(ActionController::Base.helpers.strip_tags(input)).strip
      parts = stripped_input.split(/\s+/)
      minimal_mode = parts.include?("minimal")
      non_minimal_parts = parts.reject { |part| part == "minimal" }
      url = non_minimal_parts.detect { |part| part.match?(%r{\A(?:https?://|/(?!/))}) } || parts.first
      extra_options = non_minimal_parts.reject { |part| part == url }
      [url, minimal_mode, extra_options]
    end
    private_class_method :parse_embed_input

    def self.resolve_validated_link(url, handler_before_validation)
      if handler_before_validation&.dig(:skip_validation)
        handler_before_validation[:expanded_link] || url
      else
        validate_link(input: url)
      end
    end
    private_class_method :resolve_validated_link

    def self.resolve_embed_klass(validated_link, minimal_mode, handler_before_validation)
      return UnifiedEmbed::Registry.find_liquid_tag_for(link: validated_link) unless minimal_mode
      return handler_before_validation[:klass] if handler_before_validation && MINIMAL_ALLOWLIST.include?(handler_before_validation[:klass])

      OpenGraphTag
    end
    private_class_method :resolve_embed_klass

    def self.build_tag_input(klass, validated_link, extra_options)
      return validated_link unless klass == PageTag && extra_options.any?

      ([validated_link] + extra_options).join(" ")
    end
    private_class_method :build_tag_input

    def self.validate_link(input:, retries: MAX_REDIRECTION_COUNT, method: Net::HTTP::Head)
      uri = URI.parse(input.to_s.split.first.to_s)
      unless %w[http https].include?(uri.scheme) && uri.host.present?
        raise StandardError, I18n.t("liquid_tags.unified_embed.tag.invalid_url")
      end

      return input if SKIP_VALIDATION_HOSTS.include?(uri.host)

      # Prevent SSRF and DNS-rebinding attacks by resolving once and pinning the IP
      resolved_ip = resolve_public_ip(uri.hostname)
      raise StandardError, I18n.t("liquid_tags.unified_embed.tag.invalid_url") unless resolved_ip

      # Build HTTP client with correct port and TLS based on scheme;
      # pass p_addr=nil to disable ENV proxy discovery and pin the validated IP.
      http = Net::HTTP.new(uri.host, uri.port, nil)
      http.ipaddr = resolved_ip
      http.use_ssl = true if uri.scheme == "https"
      
      # Set security timeouts to prevent hanging requests
      http.open_timeout = 10
      http.read_timeout = 15

      path = uri.path.empty? ? "/" : uri.path
      req = method.new(path + (uri.query ? "?#{uri.query}" : ""))
      req["User-Agent"] = "ForemLinkValidator/1.0 (+#{URL.url}; #{safe_user_agent})"

      response = http.request(req)

      if uri.host == "codepen.io" && response.is_a?(Net::HTTPForbidden)
        response = http.request(req)
      end

      case response
      when Net::HTTPSuccess
        input
      when Net::HTTPUnauthorized, Net::HTTPForbidden
        # Some sites block bots or require auth; consider the URL valid but we won't be able to fetch metadata
        input
      when Net::HTTPRedirection
        raise StandardError, I18n.t("liquid_tags.unified_embed.tag.too_many_redirects") if retries.zero?

        # Resolve relative redirects against the current URI
        location = response["location"]
        begin
          next_url = URI.join(uri, location).to_s
        rescue
          next_url = location
        end

        validate_link(input: next_url, retries: retries - 1)
      when Net::HTTPMethodNotAllowed
        if retries.zero? || method != Net::HTTP::Head
          raise StandardError, I18n.t("liquid_tags.unified_embed.tag.invalid_url")
        end

        validate_link(input: input, retries: retries - 1, method: Net::HTTP::Get)
      when Net::HTTPNotFound
        raise StandardError, I18n.t("liquid_tags.unified_embed.tag.not_found")
      else
        raise StandardError, I18n.t("liquid_tags.unified_embed.tag.invalid_url")
      end
    end

    def self.safe_user_agent(agent = Settings::Community.community_name)
      agent.gsub(/[^-_.()a-zA-Z0-9 ]+/, "-")
    end

    # Prevent SSRF attacks by blocking requests to private IP ranges.
    # Covers:
    #   - Loopback / localhost literals
    #   - RFC 1918 private ranges (10/8, 172.16/12, 192.168/16)
    #   - IPv4 loopback (127/8)
    #   - Link-local (169.254/16, fe80::/10)
    #   - Wildcard / unspecified (0.0.0.0/8)
    #   - IPv4-mapped IPv6 (::ffff:0:0/96) which could otherwise tunnel private IPv4
    #   - IPv6 unique-local (fc00::/7)
    # Resolution failure is treated as DENY: if we cannot confirm a host is public,
    # we must not fetch it.
    # Resolves hostname once and returns the first public IP string, or nil if
    # the hostname is blank, unresolvable, or resolves to any blocked IP.
    def self.resolve_public_ip(hostname)
      return if hostname.blank?

      clean_host = hostname.delete_prefix("[").delete_suffix("]")
      return if %w[localhost 127.0.0.1 ::1].include?(clean_host)

      begin
        ip = IPAddr.new(clean_host)
        return blocked_ip?(ip) ? nil : ip.to_s
      rescue IPAddr::InvalidAddressError, IPAddr::AddressFamilyError
        # Not a bare IP literal; fall through to DNS resolution
      end

      addresses = Addrinfo.getaddrinfo(clean_host, nil, nil, :STREAM).map { |addr| IPAddr.new(addr.ip_address) }
      return if addresses.empty? || addresses.any? { |ip| blocked_ip?(ip) }

      addresses.first.to_s
    rescue SocketError, IPAddr::InvalidAddressError, IPAddr::AddressFamilyError
      nil
    end

    def self.private_ip?(hostname)
      resolve_public_ip(hostname).nil?
    end

    # Returns true for any IP address that should be blocked from outbound fetches.
    def self.blocked_ip?(ip)
      return true if ip.loopback? || ip.private? || ip.link_local?

      BLOCKED_RANGES.any? { |range| range.include?(ip) }
    end
  end

  class FallbackTag < LiquidTagBase
    def initialize(_tag_name, url, _parse_context)
      super
      @url = url
    end

    def render(_context)
      parsed = URI.parse(@url) rescue nil
      display_text =
        if parsed&.host
          host = parsed.host.delete_prefix("www.")
          path = parsed.path.to_s.sub(%r{\A/}, "")
          [host, path.presence].compact.join(" / ")
        else
          @url.sub(%r{\Ahttps?://}i, "")
        end

      ApplicationController.render(
        partial: "liquids/open_graph",
        locals: {
          page: OpenStruct.new(main_properties_present?: false),
          url: @url,
          url_domain: display_text,
        },
      )
    end
  end
end

Liquid::Template.register_tag("embed", UnifiedEmbed::Tag)
