module Billboards
  # Picks what the article sidebar's related slot shows (RelatedCardsController): something
  # about an organization the article references (see ArticleOrganizationReference) or whose
  # related tags it carries (set by site admins, or by a Pro organization's own admins), or about
  # an upcoming Event that shares a tag with it.
  # Organizations whose related cards an admin hid are left out, admin-made billboards included.
  # Articles that match nothing get an empty slot, and the slot never takes part in the general
  # billboard rotation.
  #
  # An admin-made billboard in the post_sidebar_related placement area for a referenced
  # organization or a matching Event wins, paid (external) ones first. Otherwise the slot shows a
  # card rendered from the record: a referenced featured (Pro) organization's card, then an Event's
  # card (Events::RelatedCard), then a referenced standard organization's card
  # (Organizations::RelatedCard). Organizations matched only by a tag come last, in the same order
  # (billboard, featured card, standard card), so a tag never outranks an organization the author
  # wrote about or a matching Event. Ties are broken at random.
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

      direct_billboard ||
        featured_card(referenced_cards) || event_card || standard_card(referenced_cards) ||
        tagged_billboard || tagged_card
    end

    private

    def referenced_organization_ids
      @referenced_organization_ids ||= Organization.where(related_cards_hidden: false)
        .where(id: ArticleOrganizationReference.where(article_id: @article.id).select(:organization_id)).ids
    end

    def event_ids
      @event_ids ||= matching_event_ids
    end

    def related_billboards_active?
      return @related_billboards_active if defined?(@related_billboards_active)

      @related_billboards_active = Billboard.active_placement_areas.include?(Billboard::RELATED_PLACEMENT)
    end

    # A billboard for an organization the article references or a matching Event.
    def direct_billboard
      return unless related_billboards_active?
      return if referenced_organization_ids.empty? && event_ids.empty?

      base = billboard_scope
      pick_billboard(base.where(event_id: nil, organization_id: referenced_organization_ids)
        .or(base.where(event_id: event_ids)))
    end

    # A billboard for an organization matched only by a tag, which ranks below everything the
    # article references or matches through an Event.
    def tagged_billboard
      return unless related_billboards_active?
      return if matching_organization_tags.empty?

      pick_billboard(billboard_scope.where(event_id: nil, organization_id: tagged_organization_scope.select(:id)))
    end

    def billboard_scope
      Billboard.approved_and_published.where(placement_area: Billboard::RELATED_PLACEMENT, display_to: :all)
    end

    def pick_billboard(scope)
      scope = exclude_hidden_organizations(scope)
      scope = scope.where.not(type_of: :external) unless @article.permit_adjacent_sponsors?
      scope = untargeted(scope)
      scope = included_subforem(scope)
      scope = exclude_paused_organizations(scope)
      scope = exclude_throttled_campaigns(scope)
      scope.order(RANK_SQL, Arel.sql("RANDOM()")).first
    end

    def referenced_cards
      @referenced_cards ||= cards_for(referenced_organization_ids)
    end

    def cards_for(ids)
      return [] if ids.empty?

      Organization.where(id: ids, related_cards_hidden: false).map do |organization|
        Organizations::RelatedCard.new(organization)
      end
    end

    def featured_card(cards)
      return unless @article.permit_adjacent_sponsors?

      cards.select(&:featured?).sample
    end

    def standard_card(cards)
      cards.reject(&:featured?).sample
    end

    # Organizations matched only by a tag can be many, so only the chosen one is loaded.
    def tagged_card
      return if matching_organization_tags.empty?

      featured, standard = Organizations::RelatedCard.partition(tagged_organization_scope)
      if @article.permit_adjacent_sponsors?
        organization = featured.order(Arel.sql("RANDOM()")).first
        return Organizations::RelatedCard.new(organization, featured: true) if organization
      end

      organization = standard.order(Arel.sql("RANDOM()")).first
      Organizations::RelatedCard.new(organization, featured: false) if organization
    end

    def event_card
      return if event_ids.empty?

      event = Event.find_by(id: event_ids.sample)
      Events::RelatedCard.new(event) if event
    end

    def tagged_organization_scope
      return tagged_organizations if referenced_organization_ids.empty?

      tagged_organizations.where.not(id: referenced_organization_ids)
    end

    def tagged_organizations
      return Organization.none if matching_organization_tags.empty?

      scope = Organization.where(related_cards_hidden: false)
        .where("related_tag_names && ARRAY[?]::varchar[]", matching_organization_tags)
      @article.organization_id ? scope.where.not(id: @article.organization_id) : scope
    end

    def matching_organization_tags
      @matching_organization_tags ||= begin
        active_tags = tags.empty? ? [] : Organization.active_related_tag_names
        active_tags.empty? ? [] : Organization.preferred_tag_names(tags).select { |tag| active_tags.include?(tag) }
      end
    end

    def tags
      @tags ||= @article.cached_tag_list_array
    end

    def matching_event_ids
      event_tags = tags - %w[devchallenge]
      return [] if event_tags.empty?

      Event.published.where("end_time > ?", @now).where("tags_array && ARRAY[?]::text[]", event_tags).ids
    end

    def exclude_hidden_organizations(scope)
      scope.where("display_ads.organization_id IS NULL OR NOT EXISTS (SELECT 1 FROM organizations " \
                  "WHERE organizations.id = display_ads.organization_id AND organizations.related_cards_hidden)")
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
