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
    SAFE_CTA_URL_REGEXP = %r{\A(?:https?://|mailto:)}i

    attr_reader :organization

    def self.featured?(organization)
      FeatureFlag.enabled?(FEATURED_FLAG, FeatureFlag::Actor[organization])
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

    def latest_articles
      return [] unless featured?

      @organization.articles.published.order(published_at: :desc).limit(LATEST_ARTICLES).select(:id, :title, :path)
    end

    def cache_key
      ["related-card-organization", I18n.locale, @organization.id, @organization.updated_at.to_i,
       @organization.latest_article_updated_at.to_i, @organization.articles_count, featured?]
    end

    private

    def safe_cta_url?(url)
      url.present? && url.to_s.match?(SAFE_CTA_URL_REGEXP)
    end
  end
end
