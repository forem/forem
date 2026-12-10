module Ai
  class Embedding < Base
    DEFAULT_EMBEDDING_MODEL = if OPENROUTER
                                ENV.fetch("OPENROUTER_EMBEDDING_MODEL", "google/gemini-embedding-2").freeze
                              else
                                ENV.fetch("GEMINI_EMBEDDING_MODEL", "gemini-embedding-2").freeze
                              end
    # Gemini task types callers pass, as OpenRouter input types. The stored vectors were made with
    # RETRIEVAL_DOCUMENT and queries with RETRIEVAL_QUERY, so this mapping must reach Google intact.
    INPUT_TYPES = { "RETRIEVAL_DOCUMENT" => "search_document", "RETRIEVAL_QUERY" => "search_query" }.freeze

    def initialize(api_key: DEFAULT_KEY, model: DEFAULT_EMBEDDING_MODEL, wrapper: nil, affected_user: nil,
                   affected_content: nil, timeout: nil)
      super
    end

    def call(text, task_type: "RETRIEVAL_DOCUMENT", output_dimensionality: 768)
      if OPENROUTER
        api_url = "#{OPENROUTER_URL}/embeddings"
        body = {
          model: @model,
          input: text,
          dimensions: output_dimensionality,
          input_type: INPUT_TYPES.fetch(task_type)
        }
      else
        api_url = "#{GEMINI_URL}/models/#{@model}:embedContent?key=#{@api_key}"
        body = {
          model: "models/#{@model}",
          content: { parts: [{ text: text }] },
          outputDimensionality: output_dimensionality,
          taskType: task_type
        }
      end

      @options[:body] = body.to_json

      start_time = Time.now.to_f
      begin
        @last_response = self.class.post(api_url, @options)

        unless @last_response.success?
          error_info = @last_response.parsed_response["error"] || { "message" => "Unknown API Error" }
          raise "API Error: #{@last_response.code} - #{error_info['message']}"
        end

        parsed_response = @last_response.parsed_response
        embedding_values = parsed_response.dig("data", 0, "embedding") || parsed_response.dig("embedding", "values")

        raise 'Malformed response: "embedding" key not found.' unless embedding_values

        log_audit(latency_ms: ((Time.now.to_f - start_time) * 1000).to_i, status_code: @last_response.code)

        embedding_values
      rescue StandardError => e
        log_audit(latency_ms: ((Time.now.to_f - start_time) * 1000).to_i, status_code: @last_response&.code, error_message: e.message)
        raise e
      end
    end
  end
end
