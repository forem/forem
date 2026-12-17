module Billboards
  # Picks what the article sidebar's related slot shows (RelatedCardsController): something
  # about an organization the article references (see ArticleOrganizationReference) or an
  # upcoming Event that shares a tag with it. Articles that match nothing get an empty slot, and
  # the slot never takes part in the general billboard rotation.
  #
  # An admin-made billboard in the post_sidebar_related placement area for a matching
  # organization or Event wins, paid (external) ones first. Otherwise the slot shows a card
  # rendered from the record: a featured (Pro) organization's card, then an Event's card
  # (Events::RelatedCard), then a standard organization's card (Organizations::RelatedCard).
  # Ties are broken at random.
  #
  # The answer is shared by every viewer of the article, so a billboard is only eligible when it
  # shows to everyone: no display_to restriction, audience segment, roles, geolocation, cookie
  # requirement, browser context, page, survey exclusion or billboard tags.
  class RelatedCardSelector
    FEATURE_FLAG = :post_sidebar_related
    RANK_SQL = Arel.sql("CASE WHEN display_ads.type_of = #{Billboard.type_ofs[:external]} THEN 0 ELSE 1 END")

    def self.call(...)
      new(...).call
    end

    def self.enabled?
      FeatureFlag.enabled?(FEATURE_FLAG)
    end

    # @param article [ArticleDecorator, nil] the article being read
    def initialize(article:, now: Time.current)
      @article = article
      @now = now
    end

    # @return [Billboard, Organizations::RelatedCard, Events::RelatedCard, nil]
    def call
      return unless @article && self.class.enabled?
      return if @article.billboard_location_hidden?(Billboard::RELATED_PLACEMENT)

      billboard || featured_organization_card || event_card || standard_organization_card
    end

    private

    def organization_ids
      @organization_ids ||= referenced_organization_ids
    end

    def event_ids
      @event_ids ||= matching_event_ids
    end

    def billboard
      return if organization_ids.empty? && event_ids.empty?

      scope = Billboard.approved_and_published.where(placement_area: Billboard::RELATED_PLACEMENT, display_to: :all)
      scope = scope.where(event_id: nil, organization_id: organization_ids).or(scope.where(event_id: event_ids))
      scope = scope.where.not(type_of: :external) unless @article.permit_adjacent_sponsors?
      scope = untargeted(scope)
      scope = included_subforem(scope)
      scope = exclude_paused_organizations(scope)
      scope = exclude_throttled_campaigns(scope)
      scope.order(RANK_SQL, Arel.sql("RANDOM()")).first
    end

    def organization_cards
      @organization_cards ||= Organization.where(id: organization_ids).map do |organization|
        Organizations::RelatedCard.new(organization)
      end
    end

    def featured_organization_card
      return unless @article.permit_adjacent_sponsors?

      organization_cards.select(&:featured?).sample
    end

    def standard_organization_card
      organization_cards.reject(&:featured?).sample
    end

    def event_card
      return if event_ids.empty?

      event = Event.find_by(id: event_ids.sample)
      Events::RelatedCard.new(event) if event
    end

    def referenced_organization_ids
      ArticleOrganizationReference.where(article_id: @article.id).distinct.pluck(:organization_id)
    end

    def matching_event_ids
      tags = @article.cached_tag_list_array
      return [] if tags.empty?

      Event.published.where("end_time > ?", @now).where("tags_array && ARRAY[?]::text[]", tags).ids
    end

    def untargeted(scope)
      scope.where(audience_segment_id: nil, page_id: nil, requires_cookies: false, exclude_survey_completions: false,
                  browser_context: :all_browsers, cached_tag_list: [nil, ""])
        .where("(display_ads.target_role_names IS NULL OR cardinality(display_ads.target_role_names) = 0) " \
               "AND (display_ads.exclude_role_names IS NULL OR cardinality(display_ads.exclude_role_names) = 0)")
        .where("display_ads.target_geolocations IS NULL OR cardinality(display_ads.target_geolocations) = 0")
        .where("display_ads.exclude_article_ids IS NULL OR cardinality(display_ads.exclude_article_ids) = 0 " \
               "OR NOT (? = ANY(display_ads.exclude_article_ids))", @article.id)
    end

    def included_subforem(scope)
      subforem_id = RequestStore.store[:subforem_id]
      if subforem_id
        scope.where("display_ads.include_subforem_ids IS NULL OR cardinality(display_ads.include_subforem_ids) = 0 " \
                    "OR ? = ANY(display_ads.include_subforem_ids)", subforem_id)
      else
        scope.where("display_ads.include_subforem_ids IS NULL OR cardinality(display_ads.include_subforem_ids) = 0")
      end
    end

    def exclude_paused_organizations(scope)
      paused_org_ids = Organizations::TrackPromotionalBillboardImpressionsWorker.paused_organization_ids
      return scope if paused_org_ids.empty?

      scope.where("display_ads.organization_id IS NULL OR display_ads.organization_id NOT IN (?)", paused_org_ids)
    end

    def exclude_throttled_campaigns(scope)
      excluded_campaign_ids = Billboards::CampaignPacing.excluded_campaign_ids
      return scope if excluded_campaign_ids.empty?

      scope.where("display_ads.billboard_campaign_id IS NULL OR display_ads.billboard_campaign_id NOT IN (?)",
                  excluded_campaign_ids)
    end
  end
end
