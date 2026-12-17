module Exporter
  class DeleteExportFileWorker
    include Sidekiq::Job

    sidekiq_options queue: :low_priority, retry: 3

    def perform(s3_key)
      return unless Exporter::S3Storage.enabled? && Exporter::S3Storage.valid_key?(s3_key)

      Exporter::S3Storage.delete(s3_key)
    end
  end
end
