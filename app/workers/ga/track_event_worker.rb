module Ga
  # Sends a fallback page_view to the GA4 Measurement Protocol outside the request cycle, so
  # GaEventsController#create doesn't hold a web thread open on the Google Analytics round-trip.
  # A single attempt, matching the previous inline call: retrying could double-count an event GA
  # already accepted.
  class TrackEventWorker
    include Sidekiq::Job

    sidekiq_options queue: :medium_priority, retry: false

    def perform(client_id, event_params, options = {}) # rubocop:disable Style/OptionHash
      opts = options.is_a?(Hash) ? options : {}
      user_agent = opts["user_agent"] || event_params&.[]("user_agent")
      return if FallbackPayload.bot_user_agent?(user_agent) && !AgentPages::Audience.reader?(user_agent)

      subforem_id = opts["subforem_id"]
      measurement_id = Settings::General.ga_analytics_4_id(subforem_id: subforem_id)
      api_secret = Settings::General.ga_api_secret(subforem_id: subforem_id)
      return if measurement_id.blank? || api_secret.blank?

      TrackingService.new(
        measurement_id,
        api_secret,
        client_id,
        user_id: opts["user_id"],
        user_agent: opts["user_agent"],
        user_location: opts["user_location"],
      ).track_event("page_view", event_params)
    end
  end
end
