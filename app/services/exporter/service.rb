require "tempfile"
require "zip"

module Exporter
  class Service
    ArchiveTooLargeError = Class.new(StandardError)

    # Headroom reserved for ZIP framing and images/manifest.json when S3 is not
    # configured so image-inclusive email attachments stay under the attachment cap.
    EMAIL_ATTACHMENT_OVERHEAD_BYTES = 128.kilobytes
    DEFAULT_EXPORT_DOMAIN_PREFIX = "forem".freeze

    attr_reader :user

    EXPORTERS = [
      Exporter::Articles,
      Exporter::Comments,
    ].freeze

    def self.export_filename(date = Date.current, domain: nil)
      resolved_domain = if domain.nil?
                          Settings::General.app_domain.presence || ApplicationConfig["APP_DOMAIN"]
                        else
                          domain
                        end
      "#{condensed_domain(resolved_domain)}-export-#{date.iso8601}.zip"
    end

    def self.condensed_domain(raw_domain)
      host = extract_domain_host(raw_domain)
      condensed = host.to_s.downcase.sub(/\.+\z/, "").sub(/\Awww\.(?=[^.]+\.)/, "").gsub(/[^a-z0-9]/, "")
      condensed.presence || DEFAULT_EXPORT_DOMAIN_PREFIX
    end
    private_class_method :condensed_domain

    def self.extract_domain_host(raw_domain)
      value = raw_domain.to_s.strip
      return if value.blank?

      candidate = value.include?("://") ? value : "https://#{value.delete_prefix('//')}"
      Addressable::URI.parse(candidate).host
    rescue Addressable::URI::InvalidURIError
      value.sub(%r{\A[a-z][a-z0-9+.-]*://}i, "")
        .split(%r{[/?#]}, 2).first
        &.split("@")&.last
        &.split(":", 2)&.first
    end
    private_class_method :extract_domain_host

    def self.effective_image_limit_mb
      configured_mb = Settings::General.export_images_max_size_mb
      return configured_mb if Exporter::S3Storage.enabled?

      attachment_limit_bytes = Exporter::S3Storage.email_attachment_max_bytes
      if attachment_limit_bytes >= 1.megabyte
        [configured_mb, attachment_limit_bytes / 1.megabyte].min
      else
        (attachment_limit_bytes.to_f / 1.megabyte).round(2)
      end
    end

    def initialize(user)
      @user = user
    end

    def export(email, config: {}, include_images: false)
      exports = {}
      articles_slug = nil

      # export content with filenames
      EXPORTERS.each do |exporter|
        exporter_key = exporter.name.demodulize.downcase.to_sym
        exporter_config = config.fetch(exporter_key, {})
        articles_slug = exporter_config[:slug] if exporter == Exporter::Articles
        files = exporter.new(user).export(**exporter_config)
        files.each do |name, content|
          exports[name] = content
        end
      end

      image_export_summary = nil
      zipped_exports = build_zip_archive(exports) do |stream|
        if include_images
          image_options = config.fetch(:images, {})
          requested_max_bytes = image_options[:max_bytes] || Settings::General.export_images_max_size_bytes
          max_bytes = resolve_image_budget_bytes(requested_max_bytes, exports)
          image_export_summary = Exporter::ArticleImages.new(user, max_bytes: max_bytes)
            .write_to_zip(stream, slug: articles_slug)
        end
      end

      send_exports_by_email(
        zipped_exports,
        email,
        include_images: include_images,
        image_export_summary: image_export_summary,
      )

      update_user_export_fields

      zipped_exports.rewind
      zipped_exports
    rescue StandardError
      zipped_exports.close! if zipped_exports.respond_to?(:close!)
      raise
    end

    private

    def resolve_image_budget_bytes(requested_max_bytes, exports)
      return requested_max_bytes if Exporter::S3Storage.enabled?

      json_compressed_bytes = exports.values.sum do |content|
        Zlib::Deflate.deflate(content.to_s, Zlib::BEST_COMPRESSION).bytesize
      end
      available_for_images = Exporter::S3Storage.email_attachment_max_bytes -
        json_compressed_bytes - EMAIL_ATTACHMENT_OVERHEAD_BYTES
      available_for_images.clamp(0, requested_max_bytes)
    end

    def build_zip_archive(exports)
      tempfile = Tempfile.new(["forem-export", ".zip"], binmode: true)
      Zip::OutputStream.open(tempfile.path) do |stream|
        exports.each do |name, content|
          stream.put_next_entry(
            name,
            nil, # comment
            nil, # extra
            Zip::Entry::DEFLATED,
            Zlib::BEST_COMPRESSION,
          )
          stream.write content
        end

        yield stream if block_given?
      end
      tempfile.rewind
      tempfile
    rescue StandardError
      tempfile&.close!
      raise
    end

    def send_exports_by_email(zipped_exports, email, include_images:, image_export_summary:)
      zipped_exports.rewind
      zip_size = zipped_exports.size

      if deliver_via_s3?(zip_size: zip_size, include_images: include_images)
        deliver_s3_download_email(zipped_exports, email, image_export_summary: image_export_summary)
      else
        max_attachment_bytes = Exporter::S3Storage.email_attachment_max_bytes
        if zip_size > max_attachment_bytes
          raise ArchiveTooLargeError,
                "Export archive (#{zip_size} bytes) exceeds email attachment limit " \
                "(#{max_attachment_bytes} bytes) and AWS_EXPORTS_BUCKET_NAME is not configured"
        end

        mailer_params = { email: email, attachment: zipped_exports.read }
        mailer_params[:image_export_summary] = image_export_summary if image_export_summary.present?
        NotifyMailer.with(mailer_params).export_email.deliver_now
      end
    end

    def deliver_via_s3?(zip_size:, include_images:)
      return false unless Exporter::S3Storage.enabled?

      include_images || zip_size > Exporter::S3Storage.email_attachment_max_bytes
    end

    def deliver_s3_download_email(zipped_exports, email, image_export_summary:)
      filename = self.class.export_filename
      s3_key = Exporter::S3Storage.generate_key(user.id, filename)
      ttl = Exporter::S3Storage.default_ttl

      Exporter::S3Storage.upload(zipped_exports, s3_key: s3_key, filename: filename)
      begin
        Exporter::DeleteExportFileWorker.perform_in(ttl + Exporter::S3Storage::CLEANUP_GRACE_PERIOD, s3_key)
        Exporter::DeliverExportEmailWorker.perform_async(
          email,
          s3_key,
          ttl,
          image_export_summary&.stringify_keys,
        )
      rescue StandardError
        cleanup_uploaded_export(s3_key)
        raise
      end
    end

    def cleanup_uploaded_export(s3_key)
      Exporter::S3Storage.delete(s3_key)
    rescue StandardError => e
      Rails.logger.error("[Exporter::Service] Failed to roll back uploaded export #{s3_key}: #{e.message}")
    end

    def update_user_export_fields
      user.update!(export_requested: false, exported_at: Time.current)
    end
  end
end
