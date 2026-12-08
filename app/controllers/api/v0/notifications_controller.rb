module Api
  module V0
    class NotificationsController < ApiController
      include Api::NotificationsController

      before_action :authenticate!
    end
  end
end
