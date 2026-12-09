class ExportContentWorker
  include Sidekiq::Job

  sidekiq_options queue: :medium_priority, retry: 3, lock: :until_executed

  def perform(user_id, email, include_images = false) # rubocop:disable Style/OptionalBooleanParameter
    user = User.find_by(id: user_id)
    return unless user

    zipped_exports = Exporter::Service.new(user).export(
      email,
      include_images: ActiveModel::Type::Boolean.new.cast(include_images) || false,
    )
  rescue Exporter::Service::ArchiveTooLargeError => e
    Rails.logger.error("[ExportContentWorker] Skipping oversized attachment export for user #{user_id}: #{e.message}")
    user&.update!(export_requested: false)
  ensure
    zipped_exports.close! if zipped_exports.respond_to?(:close!)
  end
end
