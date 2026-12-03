module Api
  module V1
    class NotificationsController < ApiController
      before_action :authenticate_with_api_key!

      # The authenticated user's unread count, as the navigation bell shows it
      # (see Notifications::CountsController). Takes the user's api-key or a
      # delegated Bearer token, whose owner claim names the user.
      def count
        render json: { count: Notification.where(user_id: @user.id).from_subforem.unread.count }
      end
    end
  end
end
