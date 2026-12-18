module Api
  module V0
    class EventsController < ApiController
      skip_csrf_unless_cookie_authenticated only: %i[create update destroy fork_event end_broadcast]
      include Api::EventsController
    end
  end
end
