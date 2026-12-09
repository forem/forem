require "base64"
require "tempfile"

module Ai
  ##
  # Generates images with Google's Gemini image models (Nano Banana) through OpenRouter's
  # Images API (https://openrouter.ai/docs/guides/overview/multimodal/image-generation).
  # Takes a text prompt and optionally input images to create, edit, or compose visuals.
  #
  # When an attempt comes back without an image for a transient reason (an empty
  # result, a 408/429/5xx, a network error), it is retried once on the fallback
  # model. Refusals (OpenRouter's 403 content_policy_violation or refusal) are not
  # retried. After a failed #generate, #failure_reason says which kind of failure it was.
  #
  # @example Generate an image from text
  #   generator = Ai::ImageGenerator.new("A photorealistic cat eating a banana")
  #   result = generator.generate
  #   puts result.url if result
  #
  # @example Edit an existing image
  #   generator = Ai::ImageGenerator.new(
  #     "Add a wizard hat to this cat",
  #     input_images: ["/path/to/cat.jpg"]
  #   )
  #   result = generator.generate
  #
  # @example Configure aspect ratio
  #   generator = Ai::ImageGenerator.new(
  #     "A landscape of mountains",
  #     aspect_ratio: "16:9"
  #   )
  #   result = generator.generate
  class ImageGenerator
    VERSION = "3.0".freeze
    GenerationResult = Struct.new(:url, keyword_init: true)

    # Blank values fall back to the defaults, so an uncommented `KEY=` from .env_sample is harmless.
    IMAGE_MODEL = (ENV["OPENROUTER_IMAGE_MODEL"].presence&.strip || "google/gemini-nano-banana-2.1").freeze
    # Used for the retry after a transient failure. Unlike the others, blank disables the retry.
    IMAGE_FALLBACK_MODEL = ENV.fetch("OPENROUTER_IMAGE_FALLBACK_MODEL", "google/gemini-3.1-flash-lite-image")
      .strip.freeze
    DEFAULT_API_KEY = Ai::Base::DEFAULT_KEY

    # OpenRouter error types for a declined prompt. Retrying these wastes time and
    # money, and the user needs to change the prompt.
    REFUSAL_ERROR_TYPES = %w[content_policy_violation refusal].freeze
    RETRYABLE_STATUS_CODES = [408, 429, 500, 502, 503, 504].freeze
    # Gemini 3 image models return JPEG, older ones PNG; the stored file keeps the real type.
    IMAGE_EXTENSIONS = { "image/jpeg" => ".jpg", "image/png" => ".png", "image/webp" => ".webp" }.freeze

    # Valid aspect ratios and their corresponding resolutions
    VALID_ASPECT_RATIOS = {
      "1:1" => "1024x1024",
      "2:3" => "832x1248",
      "3:2" => "1248x832",
      "3:4" => "864x1184",
      "4:3" => "1184x864",
      "4:5" => "896x1152",
      "5:4" => "1152x896",
      "9:16" => "768x1344",
      "16:9" => "1344x768",
      "21:9" => "1536x672"
    }.freeze

    # Raised for a non-success HTTP response from the Images API.
    class ApiError < StandardError
      attr_reader :status_code, :error_type

      def initialize(message, status_code:, error_type: nil)
        super(message)
        @status_code = status_code
        @error_type = error_type
      end
    end

    include HTTParty
    base_uri "https://openrouter.ai/api/v1"

    # Why the last #generate returned nil: :refused (the model declined the
    # prompt), :transient (still no image after the retry: an empty result, or a
    # 429/5xx or network error), or :error (a non-retryable API error or an
    # upload failure).
    attr_reader :failure_reason

    # @param prompt [String] The text prompt describing the desired image
    # @param input_images [Array<String>, nil] Optional paths to input images for editing/composition
    # @param aspect_ratio [String, nil] Optional aspect ratio (e.g., "16:9", "1:1")
    # @param api_key [String] OpenRouter API key (defaults to ENV['OPENROUTER_API_KEY'])
    # @param affected_user [User, nil] The user executing the action
    def initialize(prompt, input_images: nil, aspect_ratio: nil, api_key: DEFAULT_API_KEY, affected_user: nil)
      raise ArgumentError, "Prompt cannot be blank" if prompt.blank?
      raise ArgumentError, "API key cannot be nil" if api_key.nil? && !Rails.env.test?

      if aspect_ratio && !VALID_ASPECT_RATIOS.key?(aspect_ratio)
        raise ArgumentError, "Invalid aspect ratio. Must be one of: #{VALID_ASPECT_RATIOS.keys.join(', ')}"
      end

      @prompt = prompt
      @input_images = input_images
      @aspect_ratio = aspect_ratio
      @api_key = api_key
      @affected_user = affected_user
      @options = {
        headers: {
          "Authorization" => "Bearer #{api_key}",
          "Content-Type" => "application/json",
          "X-Title" => "Forem"
        }
      }
    end

    ##
    # Generates the image and uploads it to storage.
    # Returns nil if generation fails; #failure_reason then says why.
    #
    # @return [GenerationResult, nil] A struct containing the image URL
    def generate
      @failure_reason = nil
      @image_mime_type = nil
      Rails.logger.info "==== Starting Image Generation ===="
      Rails.logger.info "Prompt: #{@prompt[0..100]}#{@prompt.length > 100 ? '...' : ''}"
      Rails.logger.info "Input images: #{@input_images&.count || 0}"
      Rails.logger.info "Aspect ratio: #{@aspect_ratio || 'default'}"

      Rails.logger.info "[1/2] Requesting image from OpenRouter..."
      image_data = request_image

      unless image_data
        Rails.logger.warn "No image data in response"
        return
      end

      Rails.logger.info "[2/2] Uploading image to storage..."
      image_url = upload_image(image_data)

      unless image_url
        Rails.logger.error "Failed to upload image"
        @failure_reason = :error
        return
      end

      Rails.logger.info "✓ Image generated successfully: #{image_url}"
      Rails.logger.info "==== Image Generation Complete ===="

      GenerationResult.new(url: image_url)
    rescue StandardError => e
      Rails.logger.error "✗ Image generation failed: #{e.class} - #{e.message}"
      Rails.logger.error e.backtrace.first(5).join("\n")
      @failure_reason = :error
      nil
    end

    private

    attr_reader :prompt, :input_images, :aspect_ratio, :api_key, :options, :affected_user

    ##
    # Tries the primary model, then the fallback model when the first attempt
    # failed for a transient reason. Sets @failure_reason when no image results.
    #
    # @return [String, nil] Base64 image data
    def request_image
      models = [IMAGE_MODEL, IMAGE_FALLBACK_MODEL.presence].compact.uniq

      models.each_with_index do |model, attempt|
        image_data, failure = attempt_generation(model, attempt)
        @failure_reason = failure
        return image_data if image_data

        break unless failure == :transient && attempt < models.size - 1

        Rails.logger.warn "Retrying image generation with #{models[attempt + 1]} (#{model} returned no image)"
      end

      nil
    end

    ##
    # Makes one generation request and classifies the outcome.
    #
    # @return [Array] [image_data, failure] where failure is nil, :refused,
    #   :transient (retryable), or :error (not retryable)
    def attempt_generation(model, attempt)
      response = call_images_api(build_request_body(model), model: model, retry_count: attempt)
      image_data = extract_image_data(response)
      image_data ? [image_data, nil] : [nil, :transient]
    rescue ApiError => e
      Rails.logger.error "✗ Image generation failed: #{e.message}"
      [nil, classify_api_error(e)]
    rescue Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNRESET, Errno::ECONNREFUSED, SocketError => e
      Rails.logger.error "✗ Image generation failed: #{e.class} - #{e.message}"
      [nil, :transient]
    end

    def classify_api_error(error)
      return :refused if REFUSAL_ERROR_TYPES.include?(error.error_type)

      RETRYABLE_STATUS_CODES.include?(error.status_code) ? :transient : :error
    end

    ##
    # Builds the request body for the Images API
    #
    # @param model [String] The model the request is for
    # @return [Hash] The request body
    def build_request_body(model)
      body = { model: model, prompt: prompt }
      body[:aspect_ratio] = aspect_ratio if aspect_ratio
      body[:input_references] = input_references if input_images&.any?
      body
    end

    ##
    # Input images (for editing/composition) as data-URL image references
    #
    # @return [Array<Hash>]
    def input_references
      input_images.map do |image_path|
        url = "data:#{detect_mime_type(image_path)};base64,#{encode_image(image_path)}"
        { type: "image_url", image_url: { url: url } }
      end
    end

    ##
    # Encodes an image file to base64
    #
    # @param image_path [String] Path to the image file
    # @return [String] Base64 encoded image data
    def encode_image(image_path)
      Base64.strict_encode64(File.read(image_path))
    end

    ##
    # Detects the MIME type from file extension
    #
    # @param image_path [String] Path to the image file
    # @return [String] MIME type
    def detect_mime_type(image_path)
      ext = File.extname(image_path).downcase
      case ext
      when ".jpg", ".jpeg"
        "image/jpeg"
      when ".png"
        "image/png"
      when ".gif"
        "image/gif"
      when ".webp"
        "image/webp"
      else
        "image/jpeg" # default
      end
    end

    ##
    # Calls the Images API to generate the image
    #
    # @param request_body [Hash] The request body
    # @param model [String] The model to call
    # @param retry_count [Integer] Which attempt this is, for the audit log
    # @return [Hash] Parsed API response
    # @raise [ApiError] for a non-success response or an error body
    def call_images_api(request_body, model:, retry_count:)
      options[:body] = request_body.to_json

      start_time = Time.now.to_f
      begin
        response = self.class.post("/images", options)
        latency_ms = ((Time.now.to_f - start_time) * 1000).to_i
        status_code = response.code

        body_error = response.parsed_response.is_a?(Hash) ? response.parsed_response["error"] : nil
        # Errors after OpenRouter accepts the request arrive as a 200 whose body holds "error",
        # with the real status in error.code.
        if !response.success? || body_error
          error_info = body_error.is_a?(Hash) ? body_error : {}
          error_status = error_info["code"].is_a?(Integer) ? error_info["code"] : status_code
          error_message = "API Error: #{error_status} - #{error_info['message'] || 'Unknown API Error'}"
          error_type = error_info.dig("metadata", "error_type")
        end

        log_audit(response, model: model, retry_count: retry_count, latency_ms: latency_ms,
                            status_code: status_code, error_message: error_message)

        raise ApiError.new(error_message, status_code: error_status, error_type: error_type) if error_message

        response.parsed_response
      rescue ApiError
        raise
      rescue StandardError => e
        latency_ms ||= ((Time.now.to_f - start_time) * 1000).to_i
        log_audit(nil, model: model, retry_count: retry_count, latency_ms: latency_ms, error_message: e.message)
        raise e
      end
    end

    def log_audit(response, model:, retry_count: 0, latency_ms: nil, status_code: nil, error_message: nil)
      usage = response&.parsed_response
      usage = usage.is_a?(Hash) ? usage["usage"] : nil
      prompt_tokens = usage&.dig("prompt_tokens")
      candidates_tokens = usage&.dig("completion_tokens")
      total_tokens = usage&.dig("total_tokens")

      AiAudit.create!(
        ai_model: model,
        wrapper_object_class: self.class.name,
        wrapper_object_version: self.class.const_defined?(:VERSION) ? self.class::VERSION : nil,
        request_body: options[:body],
        response_body: response&.parsed_response,
        retry_count: retry_count,
        affected_user: affected_user,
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

    ##
    # Extracts the first image from the API response.
    #
    # @param response [Hash] The parsed API response
    # @return [String, nil] Base64 encoded image data
    def extract_image_data(response)
      image = response.is_a?(Hash) && response["data"].is_a?(Array) ? response["data"].first : nil
      image_data = image.is_a?(Hash) ? image["b64_json"] : nil
      unless image_data
        Rails.logger.error "No image data in the API response"
        return
      end

      @image_mime_type = image["media_type"]
      Rails.logger.info "Found image data (#{image_data.length} bytes base64)"
      image_data
    end

    ##
    # Uploads the base64 image data to storage and returns the URL
    #
    # @param image_data [String] Base64 encoded image data
    # @return [String, nil] The URL of the uploaded image, or nil if upload fails
    def upload_image(image_data)
      tempfile = nil

      # Decode base64 data
      decoded_data = Base64.decode64(image_data)

      # Create a temporary file
      tempfile = Tempfile.new(["ai_generated", IMAGE_EXTENSIONS.fetch(@image_mime_type, ".png")])
      tempfile.binmode
      tempfile.write(decoded_data)
      tempfile.rewind

      # Upload using ArticleImageUploader
      uploader = ArticleImageUploader.new
      uploader.store!(tempfile)
      url = uploader.url

      Rails.logger.info "Image uploaded successfully to: #{url}"

      url
    rescue StandardError => e
      Rails.logger.error "Failed to upload image: #{e.message}"
      Rails.logger.error e.backtrace.first(5).join("\n")
      nil
    ensure
      # Cleanup temp file - ensure it's always deleted
      if tempfile
        begin
          tempfile.close unless tempfile.closed?
          path = tempfile.path
          tempfile.unlink if path && File.exist?(path)
          Rails.logger.debug { "Cleaned up temporary image file: #{path}" }
        rescue StandardError => e
          Rails.logger.warn "Failed to cleanup temp file: #{e.message}"
        end
      end
    end
  end
end
