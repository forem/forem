require "tempfile"
require "zip"

module Exporter
  class Service
    attr_reader :user

    EXPORTERS = [
      Exporter::Articles,
      Exporter::Comments,
    ].freeze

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
          max_bytes = image_options[:max_bytes] || Settings::General.export_images_max_size_bytes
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
        if zip_size > Exporter::S3Storage.email_attachment_max_bytes
          Rails.logger.warn(
            "[Exporter::Service] Export archive (#{zip_size} bytes) exceeds recommended email attachment limit " \
            "and S3 storage is not configured; falling back to email attachment.",
          )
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
      filename = "devto-export-#{Date.current.iso8601}.zip"
      s3_key = Exporter::S3Storage.generate_key(user.id, filename)
      ttl = Exporter::S3Storage.default_ttl

      Exporter::S3Storage.upload(zipped_exports, s3_key: s3_key, filename: filename)
      download_url = Exporter::S3Storage.presigned_get_url(s3_key, expires_in: ttl)
      Exporter::DeleteExportFileWorker.perform_in(ttl + 1.hour, s3_key)

      mailer_params = {
        email: email,
        download_url: download_url,
        download_expires_in_days: [(ttl / 1.day.to_f).ceil, 1].max
      }
      mailer_params[:image_export_summary] = image_export_summary if image_export_summary.present?
      NotifyMailer.with(mailer_params).export_email.deliver_now
    end

    def update_user_export_fields
      user.update!(export_requested: false, exported_at: Time.current)
    end
  end
end
