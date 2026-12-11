module Api
  module V1
    class NotificationsController < ApiController
      include Api::NotificationsController

      before_action :authenticate_with_api_key!
    end
  end
end
