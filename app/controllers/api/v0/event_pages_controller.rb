module Api
  module V0
    class EventPagesController < ApiController
      skip_csrf_unless_cookie_authenticated only: %i[create update destroy reorder preview]
      include Api::EventPagesController
    end
  end
end
