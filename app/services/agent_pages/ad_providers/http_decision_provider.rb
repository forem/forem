module AgentPages
  module AdProviders
    # Vendor-agnostic HTTP Decision API client for external agent ad networks.
    #
    # Compatible with standard publisher-assembled JSON decision endpoints (including
    # Mobian V2 `POST /v1/decision` and any future partner following the same JSON
    # contract). Enforces HTTPS, DNS-pinned SSRF protection via `SafeHttp`, a strict
    # configurable millisecond timeout, and always fails open to `nil` on any error.
    class HttpDecisionProvider
      def self.call(document:, context:)
        new(document: document, context: context).call
      end

      def initialize(document:, context:)
        @document = document
        @context = context
      end

      def call
        return unless @context.request.get? && Config.external_provider_configured?
        return unless adjacent_sponsors_permitted?

        response = perform_decision_request
        return unless response&.code == 200

        parsed = parse_json(response.body)
        return unless parsed.is_a?(Hash)

        build_ad_unit(parsed)
      rescue StandardError => e
        Rails.logger.warn("[AgentPages::AdProviders::HttpDecisionProvider] Failed open: #{e.class}: #{e.message}")
        nil
      end

      private

      def adjacent_sponsors_permitted?
        return true unless @document.article_placement?

        decorated = @document.article.is_a?(ArticleDecorator) ? @document.article : @document.article.decorate
        decorated.permit_adjacent_sponsors?
      end

      def perform_decision_request
        timeout_seconds = Config.external_decision_timeout_ms / 1_000.0
        SafeHttp.post(
          Config.external_decision_url,
          headers: request_headers,
          body: request_payload.to_json,
          open_timeout: timeout_seconds,
          read_timeout: timeout_seconds,
          timeout: timeout_seconds,
          validate_url: ->(url) { url.start_with?("https://") },
        )
      end

      def request_headers
        headers = {
          "Content-Type" => "application/json",
          "Accept" => "application/json",
          "User-Agent" => "ForemAgentPages/1.0"
        }
        if Config.external_api_key.present?
          headers[Config.external_api_auth_header] = Config.external_api_key
        end
        headers
      end

      def request_payload
        {
          request_id: @context.request.request_id.presence || SecureRandom.uuid,
          url: @document.canonical_url,
          method: @context.request.request_method,
          user_agent: @context.request.user_agent.to_s,
          client_ip: @context.client_ip.to_s,
          country: @context.country.to_s,
          format: @context.format_name,
          page: @document.decision_page_payload,
          test: @context.preview?
        }
      end

      def parse_json(body)
        JSON.parse(body.to_s)
      rescue JSON::ParserError
        nil
      end

      def build_ad_unit(parsed)
        decision_id = parsed["decision_id"].presence&.to_s
        ad = parsed["ad"]
        provider_name = Config.external_provider_name

        headers = { "X-Forem-Agent-Ad-Source" => provider_name }
        headers["X-Forem-Agent-Decision-Id"] = decision_id if decision_id

        unless ad.is_a?(Hash) && ad["content"].present?
          # Preserve decision header even when the provider returns `ad: null`.
          return AdUnit.build(source: provider_name, decision_id: decision_id, headers: headers) if decision_id

          return
        end

        impression_id = ad["impression_id"].presence&.to_s
        headers["X-Forem-Agent-Impression-Id"] = impression_id if impression_id
        ad_format = ad["format"].to_s.downcase
        content = ad["content"].to_s

        enqueue_confirmation(impression_id) if impression_id && @context.count_impressions?

        AdUnit.build(
          source: provider_name,
          markdown: ad_format == "html" ? nil : content,
          html: ad_format == "html" ? content : nil,
          placement: ad["placement"].presence || "after_paragraph:#{Config.insert_after_paragraph}",
          decision_id: decision_id,
          impression_id: impression_id,
          headers: headers,
        )
      end

      def enqueue_confirmation(impression_id)
        return if Config.external_confirm_url.blank?

        AgentPages::ConfirmExternalImpressionWorker.perform_async(impression_id)
      rescue StandardError => e
        Rails.logger.warn(
          "[AgentPages::AdProviders::HttpDecisionProvider] Confirm enqueue failed: #{e.class}: #{e.message}",
        )
      end
    end
  end
end
