module Exporter
  class DeliverExportEmailWorker
    include Sidekiq::Job

    sidekiq_options queue: :medium_priority, retry: 10

    def perform(email, s3_key, download_ttl_seconds, image_export_summary = nil)
      return unless Exporter::S3Storage.valid_key?(s3_key)

      mailer_params = {
        email: email,
        s3_key: s3_key,
        download_ttl_seconds: download_ttl_seconds.to_i
      }
      mailer_params[:image_export_summary] = image_export_summary if image_export_summary.present?

      NotifyMailer.with(mailer_params).export_email.deliver_now
    end
  end
end
