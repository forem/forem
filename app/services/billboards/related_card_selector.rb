module Billboards
  # Picks the billboard for the post_sidebar_related placement area: a card for an
  # organization the article references (see ArticleOrganizationReference) or for an upcoming
  # Event that shares a tag with it. Nothing else is eligible, so the area stays empty on
  # articles that match nothing and never competes with the general billboard rotation.
  #
  # Paid (external) cards win over Event cards, which win over standard organization cards;
  # ties are broken at random.
  #
  # The selector doesn't evaluate viewer targeting (audience segments, roles, geolocation,
  # cookie consent, browser context, pages, survey exclusions or billboard tags), so a card that
  # sets any of these is never served here rather than served to the wrong viewer.
  class RelatedCardSelector
    FEATURE_FLAG = :post_sidebar_related
    RANK_SQL = Arel.sql(
      "CASE WHEN display_ads.type_of = #{Billboard.type_ofs[:external]} THEN 0 " \
      "WHEN display_ads.event_id IS NOT NULL THEN 1 ELSE 2 END",
    )

    def self.call(...)
      new(...).call
    end

    def self.enabled?
      FeatureFlag.enabled?(FEATURE_FLAG)
    end

    # @param billboards [ActiveRecord::Relation] the Billboard relation to select from
    # @param article [ArticleDecorator, nil] the article being read
    # @param user_signed_in [Boolean] whether the visitor is signed in
    def initialize(billboards:, article:, user_signed_in:, now: Time.current)
      @billboards = billboards
      @article = article
      @user_signed_in = user_signed_in
      @now = now
    end

    def call
      return unless @article && self.class.enabled?

      organization_ids = referenced_organization_ids
      event_ids = matching_event_ids
      return if organization_ids.empty? && event_ids.empty?

      scope = @billboards.approved_and_published.where(placement_area: Billboard::RELATED_PLACEMENT)
      scope = scope.where(event_id: nil, organization_id: organization_ids).or(scope.where(event_id: event_ids))
      scope = scope.where(display_to: @user_signed_in ? %w[all logged_in] : %w[all logged_out])
      scope = scope.where.not(type_of: :external) unless @article.permit_adjacent_sponsors?
      scope = untargeted(scope)
      scope = included_subforem(scope)
      scope.order(RANK_SQL, Arel.sql("RANDOM()")).first
    end

    private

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
        .where("cardinality(display_ads.target_role_names) = 0 AND cardinality(display_ads.exclude_role_names) = 0")
        .where("cardinality(display_ads.target_geolocations) = 0")
        .where("NOT (? = ANY(display_ads.exclude_article_ids))", @article.id)
    end

    def included_subforem(scope)
      subforem_id = RequestStore.store[:subforem_id]
      return scope.where("cardinality(display_ads.include_subforem_ids) = 0") unless subforem_id

      scope.where("cardinality(display_ads.include_subforem_ids) = 0 OR ? = ANY(display_ads.include_subforem_ids)",
                  subforem_id)
    end
  end
end
