module Organizations
  # The organization card in the article sidebar's related slot, rendered on request from the
  # organization itself (see RelatedCardsController); nothing is stored per organization.
  #
  # Every organization gets the standard card. Pro organizations (the org_readme feature flag)
  # get the featured card, labelled Promoted and left out next to authors who opt out of adjacent
  # sponsors; organizations in the open_source directory category get its open source variant.
  class RelatedCard
    FEATURED_FLAG = :org_readme
    LATEST_ARTICLES = 2
    CACHE_EXPIRY = 1.hour
    FEATURED_SAMPLE_SIZE = 50
    SAFE_CTA_URL_REGEXP = %r{\A(?:https?://|mailto:)}i
    NON_SPAM_AUTHOR_SQL = "NOT EXISTS (SELECT 1 FROM users_roles " \
                          "INNER JOIN roles ON roles.id = users_roles.role_id " \
                          "WHERE users_roles.user_id = articles.user_id AND roles.name = 'spam' " \
                          "AND roles.resource_type IS NULL AND roles.resource_id IS NULL)".freeze

    attr_reader :organization

    def self.featured?(organization)
      FeatureFlag.enabled?(FEATURED_FLAG, FeatureFlag::Actor[organization])
    end

    # Splits an organization scope into Pro and other organizations without loading or checking
    # each one. Flags enabled per organization resolve in SQL; any other Flipper rule checks a random
    # sample of FEATURED_SAMPLE_SIZE organizations.
    #
    # @return [Array(ActiveRecord::Relation, ActiveRecord::Relation)] featured and standard scopes
    def self.partition(scope)
      flag = Flipper[FEATURED_FLAG]
      gates = flag.gate_values
      return [scope, scope.none] if gates.boolean

      if gates.percentage_of_actors.positive? || gates.percentage_of_time.positive? || gates.groups.any? ||
          gates.expression
        ids = scope.order(Arel.sql("RANDOM()")).limit(FEATURED_SAMPLE_SIZE).ids
        featured_ids = ids.select { |id| flag.enabled?(FeatureFlag::Actor[id]) }
        return [scope.where(id: featured_ids), scope.where(id: ids - featured_ids)]
      end

      actor_ids = gates.actors.grep(/\A[1-9]\d*\z/)
      [scope.where(id: actor_ids), scope.where.not(id: actor_ids)]
    end

    def initialize(organization, featured: self.class.featured?(organization))
      @organization = organization
      @featured = featured
    end

    def featured?
      @featured
    end

    def open_source?
      @organization.directory_categories.include?("open_source")
    end

    def category
      (@organization.directory_categories - ["open_source"]).first
    end

    def cta
      return unless featured? && !open_source?

      if @organization.header_cta? && !@organization.header_cta_dropdown? &&
          safe_cta_url?(@organization.header_cta["url"])
        { text: @organization.header_cta["text"], url: @organization.header_cta["url"] }
      elsif @organization.cta_button_text.present? && safe_cta_url?(@organization.cta_button_url)
        { text: @organization.cta_button_text, url: @organization.cta_button_url }
      end
    end

    def public_articles_count
      @public_articles_count ||= @organization.articles.published.from_subforem.where(NON_SPAM_AUTHOR_SQL).count
    end

    def latest_articles
      return [] unless featured?

      @latest_articles ||= @organization.articles.published.from_subforem.where(NON_SPAM_AUTHOR_SQL)
        .order(published_at: :desc).limit(LATEST_ARTICLES).select(:id, :title, :path).to_a
    end

    def cache_key
      [
        "related-card-organization",
        I18n.locale,
        RequestStore.store[:subforem_id],
        @organization.id,
        @organization.updated_at&.iso8601(6),
        @organization.latest_article_updated_at&.iso8601(6),
        featured?,
        featured? ? latest_articles.map(&:id) : public_articles_count,
      ]
    end

    private

    def safe_cta_url?(url)
      url.present? && url.to_s.match?(SAFE_CTA_URL_REGEXP)
    end
  end
end
