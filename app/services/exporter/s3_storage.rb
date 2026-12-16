module Exporter
  class S3Storage
    BUCKET_PREFIX = "data_exports".freeze
    MAX_TTL = 7.days.to_i
    DEFAULT_TTL = 7.days.to_i
    # Covers Deliverable#hold_until_linked's ~68-minute max replay window plus buffer
    # so a held export email signed at replay time stays valid for its full TTL.
    CLEANUP_GRACE_PERIOD = 2.hours.to_i
    DEFAULT_EMAIL_ATTACHMENT_MAX_BYTES = 5.megabytes
    # Customer.io rejects send requests over 2,548 KB. Attachments are Base64-encoded
    # (4/3 larger) into that request, so this leaves ~100 KB for the email body.
    CUSTOMERIO_ATTACHMENT_MAX_BYTES = 1792.kilobytes
    MULTIPART_CHUNK_SIZE = 10.megabytes
    CONTENT_TYPE = "application/zip".freeze
    S3_KEY_REGEX = %r{\A#{BUCKET_PREFIX}/(?<user_id>\d+)/[0-9a-fA-F-]{36}/[A-Za-z0-9._-]+\.zip\z}
    FOG_CONNECTION_OPTIONS = {
      connect_timeout: 10,
      read_timeout: 60,
      write_timeout: 60,
      retry_limit: 2
    }.freeze

    class << self
      def enabled?
        bucket.present? && (ApplicationConfig["AWS_ID"].present? || ENV["FOREM_CONTEXT"] == "forem_cloud")
      end

      def email_attachment_max_bytes
        configured = Integer(ApplicationConfig["EXPORT_EMAIL_ATTACHMENT_MAX_BYTES"].to_s, 10, exception: false)
        limit = configured&.positive? ? configured : DEFAULT_EMAIL_ATTACHMENT_MAX_BYTES
        ForemInstance.customerio_enabled? ? [limit, CUSTOMERIO_ATTACHMENT_MAX_BYTES].min : limit
      end

      def default_ttl
        configured = Integer(ApplicationConfig["EXPORT_DOWNLOAD_LINK_TTL_SECONDS"].to_s, 10, exception: false)
        return DEFAULT_TTL unless configured&.positive?

        configured.clamp(1, MAX_TTL)
      end

      def generate_key(user_id, filename = "export.zip")
        "#{BUCKET_PREFIX}/#{user_id}/#{SecureRandom.uuid}/#{sanitize_filename(filename)}"
      end

      def valid_key?(s3_key)
        s3_key.present? && S3_KEY_REGEX.match?(s3_key)
      end

      # Streams a local file/IO to private S3 storage, using S3 multipart upload
      # automatically via fog-aws when the archive meets MULTIPART_CHUNK_SIZE.
      def upload(file_or_path, s3_key:, filename:)
        raise ArgumentError, "Invalid export S3 key: #{s3_key}" unless valid_key?(s3_key)

        safe_name = sanitize_filename(filename)
        directory = storage.directories.new(key: bucket)

        with_readable_io(file_or_path) do |io|
          directory.files.create(
            key: s3_key,
            body: io,
            content_type: CONTENT_TYPE,
            content_disposition: "attachment; filename=\"#{safe_name}\"",
            public: false,
            multipart_chunk_size: MULTIPART_CHUNK_SIZE,
          )
        end

        s3_key
      end

      def presigned_get_url(s3_key, expires_in: default_ttl)
        raise ArgumentError, "Invalid export S3 key: #{s3_key}" unless valid_key?(s3_key)

        storage.get_object_url(bucket, s3_key, Time.now.to_i + expires_in)
      end

      def delete(s3_key)
        return unless valid_key?(s3_key)

        storage.delete_object(bucket, s3_key)
      rescue Excon::Error::NotFound
        Rails.logger.info("Exporter::S3Storage.delete skipped missing object #{s3_key}")
      rescue Excon::Error => e
        Rails.logger.warn("Exporter::S3Storage.delete failed for #{s3_key}: #{e.message}")
        raise
      end

      def reset_storage!
        @storage = nil
      end

      private

      def with_readable_io(file_or_path, &block)
        if file_or_path.respond_to?(:read)
          file_or_path.rewind if file_or_path.respond_to?(:rewind)
          yield file_or_path
        else
          File.open(file_or_path, "rb", &block)
        end
      end

      def sanitize_filename(filename)
        base = File.basename(filename.to_s).gsub(/[^A-Za-z0-9._-]+/, "_")
        base = "export.zip" if base.blank? || base.start_with?(".")
        base.end_with?(".zip") ? base : "#{base}.zip"
      end

      def storage
        @storage ||= Fog::Storage.new(credentials)
      end

      def credentials
        if ENV["FOREM_CONTEXT"] == "forem_cloud" && ApplicationConfig["AWS_ID"].blank?
          region = ApplicationConfig["AWS_UPLOAD_REGION"].presence ||
            ApplicationConfig["AWS_DEFAULT_REGION"].presence || "us-east-2"
          return {
            provider: "AWS",
            use_iam_profile: true,
            region: region,
            connection_options: FOG_CONNECTION_OPTIONS
          }
        end

        creds = {
          provider: "AWS",
          aws_access_key_id: ApplicationConfig["AWS_ID"],
          aws_secret_access_key: ApplicationConfig["AWS_SECRET"],
          region: ApplicationConfig["AWS_UPLOAD_REGION"].presence || ApplicationConfig["AWS_DEFAULT_REGION"],
          connection_options: FOG_CONNECTION_OPTIONS
        }
        creds[:endpoint] = ApplicationConfig["AWS_ENDPOINT"] if ApplicationConfig["AWS_ENDPOINT"].present?
        creds[:path_style] = true if ApplicationConfig["AWS_PATH_STYLE"] == "true"
        creds
      end

      # Private exports require a dedicated private bucket and must never fall back
      # to the public CarrierWave media bucket (AWS_BUCKET_NAME).
      def bucket
        ApplicationConfig["AWS_EXPORTS_BUCKET_NAME"].presence
      end
    end
  end
end
