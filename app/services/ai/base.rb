module Ai
  # A base class for calling Google's Gemini models using HTTParty, through OpenRouter's Chat
  # Completions API (https://openrouter.ai/docs/api_reference/overview) or Google's Gemini API.
  class Base
    include HTTParty
    # Every AI client calls OpenRouter, unless only GEMINI_API_KEY is set: then Gemini models are
    # called on Google's API directly (and Jev on TypeSafe's, with TYPESAFE_API_KEY).
    OPENROUTER = ENV["OPENROUTER_API_KEY"].present? || ENV["GEMINI_API_KEY"].blank?
    OPENROUTER_URL = "https://openrouter.ai/api/v1".freeze
    GEMINI_URL = "https://generativelanguage.googleapis.com/v1beta".freeze
    if OPENROUTER
      # OpenRouter serves no endpoint for gemini-2.5-pro, the Google default.
      DEFAULT_MODEL = ENV.fetch("OPENROUTER_MODEL", "google/gemini-3.1-pro-preview").freeze
      DEFAULT_LITE_MODEL = ENV.fetch("OPENROUTER_LITE_MODEL", "google/gemini-3.1-flash-lite-preview").freeze
      DEFAULT_KEY = ENV["OPENROUTER_API_KEY"].freeze
    else
      DEFAULT_MODEL = ENV.fetch("GEMINI_API_MODEL", "gemini-2.5-pro").freeze
      DEFAULT_LITE_MODEL = ENV.fetch("GEMINI_API_LITE_MODEL", "gemini-3.1-flash-lite-preview").freeze
      DEFAULT_KEY = ENV["GEMINI_API_KEY"].freeze
    end
    attr_reader :model, :last_response

    # Gemini refused the prompt because its content is prohibited (Google's PROHIBITED_CONTENT
    # block reason). Spam checks treat this as a clear violation.
    class ProhibitedContentError < StandardError; end

    def initialize(api_key: DEFAULT_KEY, model: DEFAULT_MODEL, wrapper: nil, affected_user: nil, affected_content: nil,
                   timeout: nil)
      raise ArgumentError, "API key cannot be nil" if api_key.nil? && !Rails.env.test?

      @api_key = api_key
      @model = model
      @wrapper = wrapper
      @affected_user = affected_user
      @affected_content = affected_content
      headers = { "Content-Type" => "application/json" }
      headers = headers.merge("Authorization" => "Bearer #{api_key}", "X-Title" => "Forem") if OPENROUTER
      @options = { headers: headers }
      @options[:timeout] = timeout if timeout
    end

    def call(prompt, retry_count: 0, response_mime_type: nil)
      if OPENROUTER
        api_url = "#{OPENROUTER_URL}/chat/completions"
        body = { model: @model, messages: [{ role: "user", content: prompt }] }
        body[:response_format] = { type: "json_object" } if response_mime_type == "application/json"
      else
        api_url = "#{GEMINI_URL}/models/#{@model}:generateContent?key=#{@api_key}"
        body = { contents: [{ parts: [{ text: prompt }] }] }
        body[:generationConfig] = { responseMimeType: response_mime_type } if response_mime_type
      end

      @options[:body] = body.to_json

      start_time = Time.now.to_f
      begin
        @last_response = self.class.post(api_url, @options)

        # handle_response will raise if the response is not success? or is malformed
        result = handle_response(@last_response)

        latency_ms = ((Time.now.to_f - start_time) * 1000).to_i
        status_code = @last_response.code

        log_audit(retry_count: retry_count, latency_ms: latency_ms, status_code: status_code)

        result
      rescue StandardError => e
        latency_ms = ((Time.now.to_f - start_time) * 1000).to_i
        status_code = @last_response&.code
        log_audit(retry_count: retry_count, latency_ms: latency_ms, status_code: status_code, error_message: e.message)
        raise e
      end
    end

    private

    def log_audit(retry_count: 0, latency_ms: nil, status_code: nil, error_message: nil)
      parsed = @last_response&.parsed_response
      parsed = {} unless parsed.is_a?(Hash)
      prompt_tokens = parsed.dig("usage", "prompt_tokens") || parsed.dig("usageMetadata", "promptTokenCount")
      candidates_tokens = parsed.dig("usage", "completion_tokens") ||
        parsed.dig("usageMetadata", "candidatesTokenCount")
      total_tokens = parsed.dig("usage", "total_tokens") || parsed.dig("usageMetadata", "totalTokenCount")

      AiAudit.create!(
        ai_model: @model,
        wrapper_object_class: @wrapper&.class&.name,
        wrapper_object_version: if @wrapper&.class&.const_defined?(:VERSION, false)
                                  @wrapper.class.const_get(:VERSION,
                                                           false)
                                else
                                  nil
                                end,
        request_body: @options[:body],
        response_body: @last_response&.parsed_response,
        retry_count: retry_count,
        affected_user: @affected_user,
        affected_content: @affected_content,
        prompt_token_count: prompt_tokens,
        candidates_token_count: candidates_tokens,
        total_token_count: total_tokens,
        latency_ms: latency_ms,
        status_code: status_code,
        error_message: error_message,
      )
    rescue StandardError => e
      Rails.logger.error("Failed to log AiAudit: #{e}")
    end

    def handle_response(response)
      return handle_gemini_response(response) unless OPENROUTER

      parsed_response = response.parsed_response
      # Errors after OpenRouter accepts the request arrive as a 200 whose body holds only "error".
      body_error = parsed_response.is_a?(Hash) && parsed_response["error"]
      raise_api_error(response) if !response.success? || body_error

      unless parsed_response.is_a?(Hash) && parsed_response.key?("choices")
        raise 'Malformed response: "choices" key not found.'
      end

      choice = parsed_response["choices"].first
      raise "No choices received from the API." unless choice

      # A generation that failed partway can still carry partial content; never return it as a reply.
      if choice["error"] || choice["finish_reason"] == "error"
        message = choice["error"].is_a?(Hash) ? choice["error"]["message"] : choice["error"]
        raise "API Error: generation failed - #{message || 'Unknown API Error'}"
      end

      choice.dig("message", "content")
    end

    def handle_gemini_response(response)
      unless response.success?
        error_info = response.parsed_response["error"] || { "message" => "Unknown API Error" }
        raise "API Error: #{response.code} - #{error_info['message']}"
      end

      parsed_response = response.parsed_response
      # Only the prompt-level block says the input itself was prohibited.
      if parsed_response.dig("promptFeedback", "blockReason") == "PROHIBITED_CONTENT"
        raise ProhibitedContentError, "Gemini blocked the prompt as PROHIBITED_CONTENT"
      end
      raise 'Malformed response: "candidates" key not found.' unless parsed_response.key?("candidates")

      candidate = parsed_response["candidates"].first
      raise "No candidates received from the API." unless candidate

      candidate.dig("content", "parts", 0, "text")
    end

    def raise_api_error(response)
      parsed = response.parsed_response
      error_info = parsed.is_a?(Hash) ? parsed["error"] : nil
      unless error_info.is_a?(Hash)
        error_info = { "message" => error_info.is_a?(String) ? error_info : "Unknown API Error" }
      end
      raise ProhibitedContentError, "Gemini blocked the prompt as PROHIBITED_CONTENT" if prohibited_content?(error_info)

      # On a 200 error body, error.code carries the real status.
      code = error_info["code"].is_a?(Integer) ? error_info["code"] : response.code
      raise "API Error: #{code} - #{error_info['message']}"
    end

    # OpenRouter reports every policy block as a 403 content_policy_violation and keeps Google's
    # verbatim response in metadata.raw. Only a prompt-level block (promptFeedback.blockReason) says
    # the input itself was prohibited. PROHIBITED_CONTENT is also a candidate finishReason, which is
    # about Gemini's own output, so provider_code alone is not enough. SAFETY and other blocks stay
    # ordinary errors.
    def prohibited_content?(error_info)
      metadata = error_info["metadata"]
      return false unless metadata.is_a?(Hash) && metadata["error_type"] == "content_policy_violation"

      raw = metadata["raw"]
      raw = JSON.parse(raw) if raw.is_a?(String)
      Array.wrap(raw).any? do |body|
        body.is_a?(Hash) && body.dig("promptFeedback", "blockReason") == "PROHIBITED_CONTENT"
      end
    rescue JSON::ParserError
      false
    end
  end
end
