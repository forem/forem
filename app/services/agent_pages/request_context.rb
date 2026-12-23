module AgentPages
  # Resolves whether an incoming HTTP request should be served as an Agent Page,
  # along with its mode (`:agent`, `:preview`, `:fetcher`, `:reader`), negotiated format
  # (`:markdown`, `:html`), wire Content-Type, and client metadata.
  class RequestContext
    BROWSER_UA_REGEX = %r{Mozilla/5\.0.*(?:Chrome|Firefox|Safari|Edg|Opera)}i

    attr_reader :mode, :format, :agent_token, :preview_param, :request

    def self.from_request(request, params)
      new(request, params)
    end

    def initialize(request, params)
      @request = request
      @params = params
      @preview_param = normalize_preview_param(params[Config::PREVIEW_PARAM])
      @mode = nil
      @format = nil
      @agent_token = nil

      resolve!
    end

    def client_ip
      return @client_ip if defined?(@client_ip)

      @client_ip = extract_client_ip
    end

    def country
      return @country if defined?(@country)

      @country = extract_country
    end

    def geolocation
      return @geolocation if defined?(@geolocation)

      @geolocation = extract_geolocation
    end

    def active?
      @mode.present?
    end

    def agent?
      @mode == :agent
    end

    def preview?
      @mode == :preview
    end

    def fetcher?
      @mode == :fetcher
    end

    def reader?
      @mode == :reader
    end

    def markdown?
      @format == :markdown
    end

    def html?
      @format == :html
    end

    # Public Markdown shows billboards only to clients whose impressions count, so crawlers
    # indexing it get the page alone. Every other mode decides in AdResolver.
    def billboards_allowed?
      !reader? || counted_reader?
    end

    # Never record billboard impressions or fire live external ad decisions for
    # previews, HEAD checks, fetcher crawls, or explicit test billboard overrides.
    def count_impressions?
      (agent? || (reader? && counted_reader?)) && request.get? && @params[:bb_test_id].blank?
    end

    def count_page_view?
      (agent? || reader?) && request.get? && counted_reader?
    end

    # When previewing `?agent_view=1` directly in a desktop/mobile browser, serving
    # `text/plain; charset=utf-8` renders the Markdown inline in the browser tab
    # instead of triggering a file download. Explicit `?agent_view=md` / `curl` /
    # live agents always receive `text/markdown; charset=utf-8`.
    def wire_content_type
      return "text/html; charset=utf-8" if html?

      if preview? && %w[1 true].include?(@preview_param) && browser_html_accept?
        "text/plain; charset=utf-8"
      else
        "text/markdown; charset=utf-8"
      end
    end

    def canonical_content_type
      html? ? "text/html; charset=utf-8" : "text/markdown; charset=utf-8"
    end

    def format_name
      html? ? "html" : "markdown"
    end

    def request_public_markdown!(explicit_path:)
      return if preview? || fetcher?
      return unless explicit_path || MarkdownPreference.preferred?(request.headers["Accept"],
                                                                   existing: request.format)

      @mode ||= :reader
      @format = :markdown
    end

    private

    def counted_reader?
      return @counted_reader if defined?(@counted_reader)

      @counted_reader = Audience.reader?(request.user_agent)
    end

    def resolve!
      return unless request.get? || request.head?
      return if Config.excluded_path?(request.path)

      if resolve_preview_mode!
        return
      end

      if resolve_fetcher_mode!
        return
      end

      resolve_live_agent_mode!
    end

    def resolve_preview_mode!
      return false if @preview_param.blank?
      return false unless Config.preview_enabled?

      @mode = :preview
      @agent_token = Config.matched_enabled_agent_token(request.user_agent) || "preview"
      @format = case @preview_param
                when "html" then :html
                when "auto" then negotiate_format(@agent_token)
                else :markdown
                end
      true
    end

    def resolve_fetcher_mode!
      header_value = request.headers[Config.fetcher_auth_header]
      return false unless Config.valid_fetcher_key?(header_value)

      @mode = :fetcher
      @agent_token = "fetcher"
      @format = negotiate_format(nil)
      true
    end

    def resolve_live_agent_mode!
      return false unless Config.enabled?
      return false unless Config.path_allowed?(request.path)

      # Always verify the User-Agent against in-app settings even when Fastly sets
      # X-Forem-Agent-Request, so turning an agent off takes effect immediately and
      # direct origin requests cannot spoof the header.
      matched_token = Config.matched_enabled_agent_token(request.user_agent)
      return false if matched_token.blank?

      @mode = :agent
      @agent_token = matched_token
      @format = negotiate_format(matched_token)
      true
    end

    def negotiate_format(token)
      accept = request.headers["Accept"].to_s
      if accept.match?(%r{\btext/markdown\b}i)
        return MarkdownPreference.preferred?(accept) ? :markdown : :html
      end
      return :html if accept.match?(%r{\btext/html\b}i) && accept.exclude?("*/*")
      return :html if Config.html_preferred_agent?(token)

      :markdown
    end

    def browser_html_accept?
      accept = request.headers["Accept"].to_s
      accept.match?(%r{\btext/html\b}i) && request.user_agent.to_s.match?(BROWSER_UA_REGEX)
    end

    def normalize_preview_param(value)
      return if value.blank?

      normalized = value.to_s.strip.downcase
      Config::VALID_PREVIEW_VALUES.include?(normalized) ? normalized : nil
    end

    def extract_client_ip
      request.headers["X-Forem-Agent-Client-IP"].presence ||
        request.env["HTTP_FASTLY_CLIENT_IP"].presence ||
        request.remote_ip
    end

    def extract_country
      header_country = request.headers["X-Forem-Agent-Country"].to_s.strip.upcase
      return header_country if header_country.match?(/\A[A-Z]{2}\z/)

      code = geolocation.to_s.split(Geolocation::ISO3166_SEPARATOR).first
      code if code&.match?(/\A[A-Z]{2}\z/)
    end

    def extract_geolocation
      request.headers["X-Client-Geo"].presence ||
        request.headers["X-Cacheable-Client-Geo"].presence ||
        request.headers["X-Forem-Agent-Country"].presence
    end
  end
end
