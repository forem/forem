module Api
  module Admin
    module NotificationsController
      extend ActiveSupport::Concern

      MAX_USER_IDS = 1_000

      # Creates an ExternalNotification and one notification about it for each
      # existing user.
      def create
        user_ids = user_ids!
        content = params.permit(:title, :body_markdown, user_ids: [])
        @external_notification, ids = Notifications::ExternalNotifications::Send.call(
          user_ids: user_ids, title: content[:title], body_markdown: content[:body_markdown],
        )
        @results = user_ids.map do |user_id|
          next { "user_id" => user_id, "id" => nil, "status" => "not_found" } unless ids.key?(user_id)

          { "user_id" => user_id, "id" => ids[user_id], "status" => "created" }
        end

        audit!(slug: "create_notifications",
               data: { "external_notification_id" => @external_notification.id, "created_count" => ids.size,
                       "not_found_count" => user_ids.size - ids.size })
        render :create, status: :created
      end

      # Deletes an ExternalNotification and every notification about it.
      def destroy
        external_notification = ExternalNotification.find(params[:id])
        deleted_count = ExternalNotification.transaction do
          external_notification.notifications.delete_all.tap { external_notification.destroy! }
        end

        audit!(slug: "delete_notifications",
               data: { "external_notification_id" => external_notification.id, "deleted_count" => deleted_count })
        head :no_content
      end

      private

      def user_ids!
        ids = params[:user_ids]
        integers = ids.map { |id| Integer(id.to_s, exception: false) } if ids.is_a?(Array)
        return integers.uniq if integers&.size&.between?(1, MAX_USER_IDS) && integers.all? { |id| id&.positive? }

        raise Api::Admin::ApiError.new(:invalid_user_ids,
                                       I18n.t("admin_api.errors.invalid_user_ids", limit: MAX_USER_IDS), status: 422)
      end
    end
  end
end
