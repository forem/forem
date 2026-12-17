module Api
  module V0
    class EventMembershipsController < ApiController
      skip_csrf_unless_cookie_authenticated only: %i[create update destroy reorder]
      include Api::EventMembershipsController
    end
  end
end
