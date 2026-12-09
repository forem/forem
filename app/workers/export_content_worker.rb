class ExportContentWorker
  include Sidekiq::Job

  sidekiq_options queue: :medium_priority, retry: 10, lock: :until_executed

  def perform(user_id, email, include_images = false) # rubocop:disable Style/OptionalBooleanParameter
    user = User.find_by(id: user_id)
    return unless user

    zipped_exports = Exporter::Service.new(user).export(
      email,
      include_images: ActiveModel::Type::Boolean.new.cast(include_images) || false,
    )
  ensure
    zipped_exports.close! if zipped_exports.respond_to?(:close!)
  end
end
