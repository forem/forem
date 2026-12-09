require "tempfile"
require "zip"

module Exporter
  class ArticleImages
    OPEN_TIMEOUT = 5
    READ_TIMEOUT = 15
    MAX_IMAGE_DOWNLOAD_SECONDS = 60
    MAX_REDIRECT_BODY_BYTES = 64.kilobytes
    COPY_CHUNK_SIZE = 65_536
    MAX_STEM_LENGTH = 60
    MANIFEST_PATH = "images/manifest.json".freeze
    DOWNLOAD_ERRORS = [
      HTTParty::Error,
      Net::HTTPBadResponse,
      Net::HTTPHeaderSyntaxError,
      Net::ProtocolError,
      SocketError,
      SystemCallError,
      OpenSSL::SSL::SSLError,
      IOError,
      Zlib::Error,
    ].freeze

    CONTENT_TYPE_TO_EXT = {
      "image/avif" => ".avif",
      "image/bmp" => ".bmp",
      "image/gif" => ".gif",
      "image/jpeg" => ".jpg",
      "image/jpg" => ".jpg",
      "image/png" => ".png",
      "image/svg+xml" => ".svg",
      "image/tiff" => ".tiff",
      "image/vnd.microsoft.icon" => ".ico",
      "image/webp" => ".webp",
      "image/x-icon" => ".ico"
    }.freeze

    EXT_TO_CONTENT_TYPE = CONTENT_TYPE_TO_EXT.invert.merge(
      ".jpeg" => "image/jpeg",
    ).freeze

    OCTET_STREAM_TYPES = %w[application/octet-stream binary/octet-stream].freeze
    COMPRESSIBLE_IMAGE_TYPES = %w[image/svg+xml image/bmp image/x-icon image/vnd.microsoft.icon].freeze
    TERMINAL_FETCH_STATUSES = %i[ok size_limit_exceeded].freeze

    attr_reader :user, :max_bytes

    def initialize(user, max_bytes: Settings::General.export_images_max_size_bytes)
      @user = user
      @max_bytes = max_bytes.to_i
    end

    # Streams downloaded post images (cover images + <img> sources in processed_html)
    # directly into `zip_stream` under `images/` up to `max_bytes`, followed by
    # `images/manifest.json`. Returns a summary hash describing the outcome.
    def write_to_zip(zip_stream, slug: nil)
      image_refs = collect_image_references(slug: slug)
      state = {
        total_bytes: 0,
        downloaded_count: 0,
        skipped_size_limit_count: 0,
        failed_count: 0,
        limit_reached: false,
        manifest_entries: []
      }

      image_refs.each_value do |ref|
        process_image_reference(ref, zip_stream, state)
      end

      write_manifest(zip_stream, state)
      build_summary(state)
    end

    private

    def collect_image_references(slug:)
      articles = user.articles
      articles = articles.where(slug: slug) if slug.present?

      references = {}
      articles.select(:id, :slug, :main_image, :processed_html).find_each do |article|
        add_reference(references, article.main_image, article.slug, "cover_image")
        extract_html_image_srcs(article.processed_html).each do |src|
          add_reference(references, src, article.slug, "body")
        end
      end
      references
    end

    def extract_html_image_srcs(html)
      return [] if html.blank? || !html.match?(/<img/i)

      Nokogiri::HTML.fragment(html).css("img").filter_map do |img|
        img["src"]&.strip.presence
      end
    end

    def add_reference(references, raw_url, article_slug, source)
      url = raw_url.to_s.strip
      return if url.blank? || url.match?(/\Adata:/i)

      entry = references[url] ||= { url: url, articles: [] }
      article_ref = { slug: article_slug, source: source }
      entry[:articles] << article_ref unless entry[:articles].include?(article_ref)
    end

    def process_image_reference(ref, zip_stream, state)
      if state[:limit_reached] || remaining_bytes(state) <= 0
        state[:limit_reached] = true
        record_skipped(ref, state, reason: "bundle_size_limit_reached")
        return
      end

      status, payload = fetch_image(ref[:url], remaining_bytes(state))
      case status
      when :ok
        store_downloaded_image(ref, payload, zip_stream, state)
      when :size_limit_exceeded
        state[:limit_reached] = true
        record_skipped(ref, state, reason: "exceeds_bundle_limit")
      else
        record_failure(ref, state, reason: payload)
      end
    ensure
      payload[:tempfile].close! if payload.is_a?(Hash) && payload[:tempfile].respond_to?(:close!)
    end

    def store_downloaded_image(ref, payload, zip_stream, state)
      state[:downloaded_count] += 1
      archive_path = build_archive_path(
        index: state[:downloaded_count],
        url: ref[:url],
        content_type: payload[:content_type],
      )

      write_file_to_zip(zip_stream, archive_path, payload[:tempfile], payload[:content_type])

      state[:total_bytes] += payload[:bytes]
      state[:manifest_entries] << {
        url: ref[:url],
        path: archive_path,
        status: "downloaded",
        bytes: payload[:bytes],
        content_type: payload[:content_type],
        articles: ref[:articles]
      }
    end

    def record_skipped(ref, state, reason:)
      state[:skipped_size_limit_count] += 1
      state[:manifest_entries] << {
        url: ref[:url],
        path: nil,
        status: "skipped_size_limit",
        reason: reason,
        articles: ref[:articles]
      }
    end

    def record_failure(ref, state, reason:)
      state[:failed_count] += 1
      state[:manifest_entries] << {
        url: ref[:url],
        path: nil,
        status: "failed",
        reason: reason,
        articles: ref[:articles]
      }
    end

    def fetch_image(url, budget_bytes)
      if url.start_with?("/") && !url.start_with?("//")
        local_result = fetch_local_upload(url, budget_bytes)
        return local_result if local_result
      end

      last_error = "download_failed"
      fetch_candidates_for(url).each do |candidate|
        status, payload = download_remote_image(candidate, budget_bytes)
        return [status, payload] if TERMINAL_FETCH_STATUSES.include?(status)

        last_error = payload
      end

      [:error, last_error]
    end

    def fetch_local_upload(relative_url, budget_bytes)
      path_only = URI.parse(relative_url).path
      return unless path_only&.start_with?("/uploads/")

      uploads_root = Rails.public_path.join("uploads").to_s
      candidate_path = File.expand_path(path_only.delete_prefix("/"), Rails.public_path.to_s)
      return unless candidate_path.start_with?("#{uploads_root}/")
      return unless File.file?(candidate_path) && !File.symlink?(candidate_path)

      ext = File.extname(candidate_path).downcase
      content_type = EXT_TO_CONTENT_TYPE[ext]
      return [:error, "non_image_content_type"] unless content_type

      size = File.size(candidate_path)
      return [:error, "empty_response"] if size.zero?
      return [:size_limit_exceeded, nil] if size > budget_bytes

      tempfile = Tempfile.new(["export_img", ext], binmode: true)
      File.open(candidate_path, "rb") { |src| IO.copy_stream(src, tempfile) }
      tempfile.rewind

      [:ok, { tempfile: tempfile, bytes: size, content_type: content_type }]
    rescue URI::InvalidURIError
      nil
    rescue StandardError => e
      tempfile&.close!
      Rails.logger.warn("[Exporter::ArticleImages] Failed reading local upload #{relative_url}: #{e.message}")
      [:error, "download_failed"]
    end

    def fetch_candidates_for(url)
      return ["https:#{url}"] if url.start_with?("//")
      return [URL.url(url)] if url.start_with?("/")

      if Images::Optimizer.cloudflare_enabled? && url.start_with?(Images::Optimizer.cloudflare_prefix)
        origin = extract_cloudflare_origin_url(url)
        return [origin, url].uniq if origin.present?
      end

      [url]
    end

    def extract_cloudflare_origin_url(url)
      extracted = Images::Optimizer.extract_suffix_url(url)
      return if extracted.blank? || extracted == url

      uri = URI.parse(extracted)
      extracted if %w[http https].include?(uri.scheme) && uri.host.present?
    rescue URI::InvalidURIError
      nil
    end

    def download_remote_image(fetch_url, budget_bytes)
      tempfile = Tempfile.new(["export_img", ".bin"], binmode: true)
      result = stream_remote_image(fetch_url, budget_bytes, tempfile)
      tempfile.close! unless result.first == :ok
      result
    rescue SafeHttp::BlockedUrlError
      tempfile&.close!
      [:error, "blocked_url"]
    rescue SafeHttp::TooManyRedirectsError
      tempfile&.close!
      [:error, "too_many_redirects"]
    rescue Timeout::Error
      tempfile&.close!
      [:error, "timeout"]
    rescue *DOWNLOAD_ERRORS => e
      tempfile&.close!
      Rails.logger.warn("[Exporter::ArticleImages] Failed downloading #{fetch_url}: #{e.class}: #{e.message}")
      [:error, "download_failed"]
    end

    def stream_remote_image(fetch_url, budget_bytes, tempfile)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + MAX_IMAGE_DOWNLOAD_SECONDS
      stream_state = {
        bytes_written: 0,
        redirect_bytes: 0,
        content_type: nil,
        checked_headers: false,
        deadline: deadline
      }

      catch(:abort_download) do
        response = SafeHttp.get(
          fetch_url,
          stream_body: true,
          open_timeout: OPEN_TIMEOUT,
          read_timeout: READ_TIMEOUT,
          headers: request_headers,
        ) do |fragment|
          handle_stream_fragment(fragment, fetch_url, budget_bytes, tempfile, stream_state)
        end

        finalize_streamed_response(response, fetch_url, tempfile, stream_state)
      end
    end

    def handle_stream_fragment(fragment, fetch_url, budget_bytes, tempfile, stream_state)
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) > stream_state[:deadline]
        throw(:abort_download, [:error, "timeout"])
      end

      code = fragment.code.to_i
      return handle_redirect_fragment(fragment, stream_state) if (300..399).cover?(code)

      throw(:abort_download, [:error, "http_#{code}"]) unless (200..299).cover?(code)

      validate_stream_headers!(fragment, fetch_url, budget_bytes, stream_state) unless stream_state[:checked_headers]

      chunk = fragment.to_s
      return if chunk.empty?

      if stream_state[:bytes_written] + chunk.bytesize > budget_bytes
        throw(:abort_download, [:size_limit_exceeded, nil])
      end

      tempfile.write(chunk)
      stream_state[:bytes_written] += chunk.bytesize
    end

    def handle_redirect_fragment(fragment, stream_state)
      stream_state[:redirect_bytes] += fragment.to_s.bytesize
      return unless stream_state[:redirect_bytes] > MAX_REDIRECT_BODY_BYTES

      throw(:abort_download, [:error, "redirect_body_too_large"])
    end

    def validate_stream_headers!(fragment, fetch_url, budget_bytes, stream_state)
      stream_state[:checked_headers] = true
      content_type = normalize_content_type(fragment.http_response["content-type"])
      stream_state[:content_type] = content_type
      throw(:abort_download, [:error, "non_image_content_type"]) unless allowed_content_type?(content_type, fetch_url)

      declared_length = Integer(fragment.http_response["content-length"].to_s, 10, exception: false)
      throw(:abort_download, [:size_limit_exceeded, nil]) if declared_length && declared_length > budget_bytes
    end

    def finalize_streamed_response(response, fetch_url, tempfile, stream_state)
      throw(:abort_download, [:error, "http_#{response.code}"]) unless (200..299).cover?(response.code.to_i)

      content_type = stream_state[:content_type] || normalize_content_type(response.headers["content-type"])
      throw(:abort_download, [:error, "non_image_content_type"]) unless allowed_content_type?(content_type, fetch_url)
      throw(:abort_download, [:error, "empty_response"]) if stream_state[:bytes_written].zero?

      tempfile.rewind
      effective_type = resolve_effective_content_type(content_type, fetch_url)
      [:ok, { tempfile: tempfile, bytes: stream_state[:bytes_written], content_type: effective_type }]
    end

    def request_headers
      { "User-Agent" => "#{Settings::Community.community_name} (#{URL.url})" }
    end

    def normalize_content_type(raw_header)
      raw_header.to_s.split(";").first.to_s.strip.downcase.presence
    end

    def allowed_content_type?(content_type, url)
      return false if content_type.blank?
      return true if content_type.start_with?("image/")
      return EXT_TO_CONTENT_TYPE.key?(url_extension(url)) if OCTET_STREAM_TYPES.include?(content_type)

      false
    end

    def resolve_effective_content_type(content_type, url)
      return EXT_TO_CONTENT_TYPE.fetch(url_extension(url), content_type) if OCTET_STREAM_TYPES.include?(content_type)

      content_type
    end

    def url_extension(url)
      path = URI.parse(url).path.to_s
      File.extname(path).downcase
    rescue URI::InvalidURIError
      ""
    end

    def build_archive_path(index:, url:, content_type:)
      ext = CONTENT_TYPE_TO_EXT[content_type] ||
        (EXT_TO_CONTENT_TYPE.key?(url_extension(url)) ? url_extension(url) : ".bin")
      stem = sanitized_stem(url)
      "images/#{format('%04d', index)}-#{stem}#{ext}"
    end

    def sanitized_stem(url)
      path = URI.parse(url).path.to_s
      basename = File.basename(path, File.extname(path))
      cleaned = basename.gsub(/[^A-Za-z0-9_-]+/, "_").gsub(/\A_+|_+\z/, "")
      cleaned = "image" if cleaned.blank?
      cleaned[0, MAX_STEM_LENGTH]
    rescue URI::InvalidURIError
      "image"
    end

    def write_file_to_zip(zip_stream, entry_name, tempfile, content_type)
      compression_level = if COMPRESSIBLE_IMAGE_TYPES.include?(content_type)
                            Zlib::BEST_COMPRESSION
                          else
                            Zlib::NO_COMPRESSION
                          end
      zip_stream.put_next_entry(
        entry_name,
        nil,
        nil,
        Zip::Entry::DEFLATED,
        compression_level,
      )
      tempfile.rewind
      while (chunk = tempfile.read(COPY_CHUNK_SIZE))
        zip_stream.write(chunk)
      end
    end

    def write_manifest(zip_stream, state)
      manifest = build_summary(state).merge(images: state[:manifest_entries])
      zip_stream.put_next_entry(
        MANIFEST_PATH,
        nil,
        nil,
        Zip::Entry::DEFLATED,
        Zlib::BEST_COMPRESSION,
      )
      zip_stream.write(JSON.pretty_generate(manifest))
    end

    def build_summary(state)
      {
        limit_bytes: max_bytes,
        limit_mb: formatted_limit_mb,
        total_bytes: state[:total_bytes],
        downloaded_count: state[:downloaded_count],
        skipped_size_limit_count: state[:skipped_size_limit_count],
        failed_count: state[:failed_count],
        limit_reached: state[:limit_reached]
      }
    end

    def formatted_limit_mb
      return max_bytes / 1.megabyte if (max_bytes % 1.megabyte).zero?

      (max_bytes.to_f / 1.megabyte).round(2)
    end

    def remaining_bytes(state)
      max_bytes - state[:total_bytes]
    end
  end
end
