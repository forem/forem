module Api
  module NotificationsController
    extend ActiveSupport::Concern

    # The authenticated user's unread notifications count, across every subforem.
    def count
      render json: { count: Notification.where(user_id: @user.id).unread.count }
    end
  end
end
