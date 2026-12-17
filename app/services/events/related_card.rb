module Events
  # The Event card in the article sidebar's related slot, rendered on request from the Event
  # itself (see RelatedCardsController) for articles that share one of its tags until it ends;
  # nothing is stored per Event.
  class RelatedCard
    CACHE_EXPIRY = 1.hour

    attr_reader :event

    def initialize(event)
      @event = event
    end

    def label
      key = @event.challenge? || @event.live_stream? ? @event.type_of : "other"
      I18n.t("views.related_cards.event.labels.#{key}", community: Settings::Community.community_name)
    end

    def cache_key
      [
        "related-card-event",
        I18n.locale,
        Settings::Community.community_name,
        @event.id,
        @event.updated_at&.iso8601(6),
        (@event.page&.path if @event.delegate_to_page?),
      ]
    end
  end
end
