module Ai
  module GeminiDecision
    ##
    # Client for Google's Gemini Decision 1 through OpenRouter's Decisions API
    # (https://openrouter.ai/docs/guides/features/decisions), which is in alpha, or Google's
    # Decisions API (https://aistudio.google.com/docs/decisions-api) when Ai::Base::OPENROUTER is false.
    #
    # Gemini Decision 1 (`google/gemini-decision-1`) evaluates typed questions (Noul, Choice,
    # Score) over shared state in a single prefill forward pass and returns calibrated outcome
    # probabilities with zero output tokens.
    #
    # Accepts questions built with `Ai::TypeSafe::Questions` and returns an `Ai::TypeSafe::Result`
    # so every judgment function in Forem can run on either Gemini Decision 1 or TypeSafe Jev
    # without duplicating question definitions or threshold policies.
    #
    # Wire-format adaptations from Forem's structured System One representation:
    # - Structured Hash/Array `state` is serialized to a JSON string, as Gemini reads it best.
    # - Question keys outside `[A-Za-z0-9_-]{1,64}` (such as `"tag::javascript"` or `"tag::c#"`)
    #   are mapped to collision-free wire keys and restored on the returned `Result`.
    # - Structured Hash/Array question instructions, criteria values and score levels are
    #   serialized to JSON strings, and `nil` choice descriptions become `""`.
    #
    # A question Gemini declines comes back as a `refusal` answer, which `Result` reports as a
    # missing answer. When every question is refused the call raises Error, so callers fail open.
    class Client
      include HTTParty

      DEFAULT_MODEL = if Ai::Base::OPENROUTER
                        (ENV["OPENROUTER_DECISION_MODEL"].presence || "google/gemini-decision-2").freeze
                      else
                        (ENV["GEMINI_DECISION_API_MODEL"].presence || "gemini-decision-2").freeze
                      end
      TIMEOUT_SECONDS = 10
      MAX_RETRIES = 3
      FAIL_FAST = { timeout: 5, max_retries: 0 }.freeze
      RETRYABLE_STATUS_CODES = [429, 500, 502, 503, 504, 529].freeze
      NETWORK_ERRORS = [Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Errno::ECONNRESET,
                        Errno::ECONNREFUSED].freeze

      CIRCUIT_FAILURE_THRESHOLD = 5
      CIRCUIT_WINDOW = 1.minute
      CIRCUIT_COOLDOWN = 2.minutes
      CIRCUIT_FAILURES_KEY = "ai:gemini_decision:circuit:failures".freeze
      CIRCUIT_OPEN_KEY = "ai:gemini_decision:circuit:open".freeze

      VALID_QUESTION_KEY = /\A[A-Za-z0-9_-]{1,64}\z/

      class Error < StandardError
        attr_reader :status_code

        def initialize(message, status_code: nil)
          super(message)
          @status_code = status_code
        end
      end

      # Raised without calling the API while the circuit breaker is open.
      class CircuitOpenError < Error; end

      class << self
        def circuit_open?
          Rails.cache.exist?(CIRCUIT_OPEN_KEY, local_cache: false)
        end

        # Counts an outage-type failure (timeout, connection error, 429 or 5xx) and opens the
        # circuit once there are enough of them in the window.
        def record_outage_failure
          failures = Rails.cache.increment(CIRCUIT_FAILURES_KEY, 1, expires_in: CIRCUIT_WINDOW)
          return unless failures.to_i >= CIRCUIT_FAILURE_THRESHOLD

          Rails.cache.write(CIRCUIT_OPEN_KEY, true, expires_in: CIRCUIT_COOLDOWN)
          Rails.cache.delete(CIRCUIT_FAILURES_KEY)
          Rails.logger.warn("Gemini Decision circuit breaker opened for #{CIRCUIT_COOLDOWN.inspect} after " \
                            "#{failures} failures")
        rescue StandardError => e
          Rails.logger.error("Gemini Decision circuit breaker failed to record a failure: #{e}")
        end
      end

      attr_reader :model, :last_response

      def initialize(api_key: Ai::Base::DEFAULT_KEY, model: DEFAULT_MODEL, wrapper: nil, affected_user: nil,
                     affected_content: nil, timeout: TIMEOUT_SECONDS, max_retries: MAX_RETRIES)
        raise ArgumentError, "API key cannot be nil" if api_key.blank? && !Rails.env.test?

        @api_key = api_key
        @model = model
        @wrapper = wrapper
        @affected_user = affected_user
        @affected_content = affected_content
        @timeout = timeout
        @max_retries = max_retries
      end

      ##
      # Evaluates the questions against the shared input state.
      #
      # @param state [String, Hash, Array] Application state; a Hash or Array is serialized as JSON.
      # @param questions [Hash{String,Symbol => Hash}] Question id => question built with
      #   Ai::TypeSafe::Questions.
      # @param images [Array<Hash>, nil] Optional multimodal image parts
      #   (`{ type: "image", data:, mime_type:, resolution: }`). Formatted as `image_url` data URLs on OpenRouter
      #   and normalized inline `type: "image"` parts on Google's API (all image payloads are replaced with
      #   `"[omitted]"` before persisting to `AiAudit.request_body`).
      # @return [Ai::TypeSafe::Result]
      def evaluate(state:, questions:, images: nil)
        raise ArgumentError, "At least one question is required" if questions.blank?
        if self.class.circuit_open?
          raise CircuitOpenError, "Gemini Decision circuit breaker is open; skipping the call"
        end

        wire_questions, wire_to_original = normalize_questions(questions)
        payload = {
          model: @model,
          questions: wire_questions
        }
        payload[Ai::Base::OPENROUTER ? :state : :input] = format_input(state, images)
        body = payload.to_json
        attempt = 0

        begin
          start_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @last_response = nil
          @last_response = self.class.post(api_url, body: body, headers: headers, timeout: @timeout)
          result = handle_response(@last_response, wire_to_original)
          log_audit(body, retry_count: attempt, latency_ms: elapsed_ms(start_time))
          result
        rescue Ai::Base::ProhibitedContentError => e
          log_audit(body, retry_count: attempt, latency_ms: elapsed_ms(start_time), error_message: e.message)
          raise
        rescue Error, *NETWORK_ERRORS => e
          log_audit(body, retry_count: attempt, latency_ms: elapsed_ms(start_time), error_message: e.message)

          raise unless retryable?(e)

          self.class.record_outage_failure
          raise if attempt >= @max_retries || self.class.circuit_open?

          attempt += 1
          sleep(backoff_seconds(attempt)) unless Rails.env.test?
          retry
        end
      end

      private

      def api_url
        Ai::Base::OPENROUTER ? "https://openrouter.ai/api/alpha/decisions" : "#{Ai::Base::GEMINI_URL}/decisions"
      end

      def headers
        return { "x-goog-api-key" => @api_key.to_s, "Content-Type" => "application/json" } unless Ai::Base::OPENROUTER

        {
          "Authorization" => "Bearer #{@api_key}",
          "Content-Type" => "application/json",
          "X-Title" => "Forem"
        }
      end

      def format_input(state, images)
        text = format_state(state)
        return text if images.blank?

        if Ai::Base::OPENROUTER
          [text, *images.map { |img| format_openrouter_image(img) }]
        else
          [{ type: "text", text: text }, *images.map { |img| format_google_image(img) }]
        end
      end

      def format_openrouter_image(img)
        mime = img[:mime_type] || img["mime_type"] || "image/jpeg"
        data = img[:data] || img["data"]
        { type: "image_url", image_url: { url: "data:#{mime};base64,#{data}" } }
      end

      def format_google_image(img)
        img.stringify_keys.merge("type" => "image")
      end

      def format_state(state)
        state = state.to_json unless state.is_a?(String)
        state.empty? ? " " : state
      end

      def normalize_questions(questions)
        string_keyed = questions.transform_keys(&:to_s)
        used_keys = string_keyed.keys.grep(VALID_QUESTION_KEY).to_set
        wire_questions = {}
        wire_to_original = {}

        string_keyed.each do |original_key, question|
          wire_key = if original_key.match?(VALID_QUESTION_KEY) && !wire_to_original.key?(original_key)
                       original_key
                     else
                       allocate_wire_key(original_key, used_keys)
                     end
          used_keys.add(wire_key)
          wire_to_original[wire_key] = original_key
          wire_questions[wire_key] = normalize_question(question)
        end

        [wire_questions, wire_to_original]
      end

      def allocate_wire_key(original_key, used_keys)
        slug = original_key.gsub(/[^A-Za-z0-9_-]+/, "_").gsub(/\A_+|_+\z/, "")
        candidate = slug.first(64).presence || "q"
        return candidate unless used_keys.include?(candidate)

        digest = Digest::SHA256.hexdigest(original_key)[0, 8]
        prefix = slug.first(55).presence || "q"
        "#{prefix}_#{digest}"
      end

      def normalize_question(question)
        type = (question[:type] || question["type"]).to_s
        raw_instructions = question[:instructions] || question["instructions"]
        raw_criteria = question.key?(:criteria) ? question[:criteria] : question["criteria"]

        normalized = {
          "type" => type,
          "instructions" => format_instructions(raw_instructions)
        }

        case type
        when "noul"
          criteria = format_noul_criteria(raw_criteria)
          normalized["criteria"] = criteria if criteria.present?
        when "choice"
          normalized["criteria"] = format_choice_criteria(raw_criteria)
        when "score"
          normalized["criteria"] = format_score_criteria(raw_criteria)
        end

        normalized
      end

      def format_instructions(instructions)
        stringify_value(instructions)
      end

      def format_noul_criteria(criteria)
        return unless criteria.is_a?(Hash)

        criteria = criteria.stringify_keys.slice("true", "false").compact
          .transform_values { |value| stringify_value(value) }
        # Google's API names them true_description and false_description.
        Ai::Base::OPENROUTER ? criteria : criteria.transform_keys { |key| "#{key}_description" }
      end

      def format_choice_criteria(criteria)
        return {} unless criteria.is_a?(Hash)

        criteria.to_h do |option_key, description|
          [option_key.to_s, description.nil? ? "" : stringify_value(description)]
        end
      end

      def format_score_criteria(criteria)
        Array(criteria).map { |level| stringify_value(level) }
      end

      def stringify_value(value)
        value.is_a?(String) ? value : value.to_json
      end

      def handle_response(response, wire_to_original)
        unless response.success?
          raise_api_error(response)
        end

        parsed = response.parsed_response
        unless parsed.is_a?(Hash) && parsed["answers"].is_a?(Hash)
          raise Error, 'Malformed Gemini Decision response: "answers" key not found.'
        end

        raise Error, "Gemini Decision refused every question" if all_refused?(parsed["answers"])

        remapped_answers = parsed["answers"].transform_keys { |wire_key| wire_to_original.fetch(wire_key, wire_key) }
        Ai::TypeSafe::Result.new(
          parsed.merge(
            "model" => parsed["model"] || @model,
            "answers" => remapped_answers,
          ),
        )
      end

      def all_refused?(answers)
        answers.any? && answers.values.all? { |answer| answer.is_a?(Hash) && answer["type"] == "refusal" }
      end

      def raise_api_error(response)
        body = response.parsed_response
        error_obj = body.is_a?(Hash) ? body["error"] : nil
        message = extract_error_message(body, error_obj)

        # Only Google's API reports prohibited input; OpenRouter's has no equivalent.
        if error_obj.is_a?(Hash) && error_obj["code"] == "prohibited_content"
          raise Ai::Base::ProhibitedContentError,
                "Gemini Decision blocked the input as prohibited_content: #{message || 'Prohibited content'}"
        end

        raise Error.new("Gemini Decision API Error: #{response.code} - #{message || 'Unknown API Error'}",
                        status_code: response.code)
      end

      def extract_error_message(body, error_obj)
        if error_obj.is_a?(Hash)
          error_obj["message"]
        elsif error_obj.is_a?(String)
          error_obj
        elsif body.is_a?(Hash)
          body["detail"]
        end
      end

      def retryable?(error)
        return true unless error.is_a?(Error)

        RETRYABLE_STATUS_CODES.include?(error.status_code)
      end

      # Honors retry-after when present, otherwise exponential backoff: 1s, 2s, 4s.
      def backoff_seconds(attempt)
        retry_after = @last_response&.headers&.[]("retry-after").to_f
        return retry_after.clamp(0, 30) if retry_after.positive?

        2**(attempt - 1)
      end

      def elapsed_ms(start_time)
        ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start_time) * 1000).to_i
      end

      def log_audit(body, retry_count: 0, latency_ms: nil, error_message: nil)
        parsed = @last_response&.parsed_response
        parsed = nil unless parsed.is_a?(Hash)
        tokens = extract_token_counts(parsed&.dig("usage"))

        AiAudit.create!(
          ai_model: parsed&.dig("model") || @model,
          wrapper_object_class: @wrapper&.class&.name,
          wrapper_object_version: wrapper_version,
          request_body: sanitize_request_body_for_audit(body),
          response_body: parsed,
          retry_count: retry_count,
          affected_user: @affected_user,
          affected_content: @affected_content,
          prompt_token_count: tokens[:input],
          candidates_token_count: tokens[:output],
          total_token_count: tokens[:total],
          latency_ms: latency_ms,
          status_code: @last_response&.code,
          error_message: error_message,
        )
      rescue StandardError => e
        Rails.logger.error("Failed to log Gemini Decision AiAudit: #{e}")
      end

      def extract_token_counts(usage)
        input = usage&.dig("input_tokens") || usage&.dig("total_input_tokens")
        output = usage&.dig("output_tokens") || usage&.dig("total_output_tokens")
        total = usage&.dig("total_tokens")
        total ||= input + output if input && output
        { input: input, output: output, total: total }
      end

      def sanitize_request_body_for_audit(body)
        parsed = JSON.parse(body)
        %w[input state].each do |key|
          next unless parsed[key].is_a?(Array)

          parsed[key] = parsed[key].map { |part| sanitize_part_for_audit(part) }
        end
        parsed
      end

      def sanitize_part_for_audit(part)
        return part unless part.is_a?(Hash)

        if part["type"] == "image"
          part.merge("data" => "[omitted]")
        elsif part["type"] == "image_url" && part["image_url"].is_a?(Hash)
          part.merge("image_url" => part["image_url"].merge("url" => "[omitted]"))
        else
          part
        end
      end

      def wrapper_version
        return unless @wrapper&.class&.const_defined?(:VERSION, false)

        @wrapper.class.const_get(:VERSION, false)
      end
    end
  end
end
