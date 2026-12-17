module Articles
  # Finds the organizations an article points readers at. Explicit references fill the
  # MAX_ORGANIZATIONS slots before exact, case-sensitive verified names in the prose.
  # Returns a Hash of organization id => Array of ArticleOrganizationReference source names.
  class OrganizationReferenceExtractor
    MAX_ORGANIZATIONS = 20
    MAX_EXPLICIT_SLUGS = 500
    NAME_MIN_LENGTH = 3
    VERIFIED_ORG_NAMES_CACHE_KEY = "articles/verified_org_names".freeze
    VERIFIED_ORG_NAMES_TTL = 5.minutes

    def self.call(...)
      new(...).call
    end

    def self.default_domains
      [Settings::General.app_domain, *Subforem.cached_domains].compact_blank.uniq
    end

    def self.verified_org_names
      return fetch_verified_org_names if Rails.cache.is_a?(ActiveSupport::Cache::NullStore)

      MemoryFirstCache.fetch(
        VERIFIED_ORG_NAMES_CACHE_KEY,
        memory_expires_in: VERIFIED_ORG_NAMES_TTL,
        redis_expires_in: VERIFIED_ORG_NAMES_TTL,
      ) { fetch_verified_org_names }
    end

    def self.fetch_verified_org_names
      rows = Organization.where(verified: true).pluck(:id, :name)
      return {} if rows.empty?

      topic_names = Tag.where(supported: true, name: rows.map { |_id, name| name.downcase }.uniq)
        .pluck(:name).to_set

      rows.each_with_object({}) do |(id, name), map|
        next if name.blank? || name.length < NAME_MIN_LENGTH
        next if topic_names.include?(name.downcase)

        (map[name] ||= []) << id
      end
    end
    private_class_method :fetch_verified_org_names

    def initialize(article, domains: nil, verified_org_names: nil)
      @article = article
      @domains = domains || self.class.default_domains
      @verified_org_names = verified_org_names || self.class.verified_org_names
    end

    def call
      return {} if @article.body_markdown.blank?

      document = OrganizationReferenceDocument.new(@article.body_markdown, @domains)
      references = explicit_references(document.slugs_by_source)
      add_verified_names(document, references) if @verified_org_names.any?
      references
    end

    private

    def explicit_references(slugs_by_source)
      all_slugs = slugs_by_source.values.flatten.uniq.first(MAX_EXPLICIT_SLUGS)
      return {} if all_slugs.empty?

      ids_by_slug = resolve_organization_ids(all_slugs)
      collect_explicit_references(slugs_by_source, ids_by_slug)
    end

    def resolve_organization_ids(slugs)
      resolved = {}
      %i[slug old_slug old_old_slug].each do |column|
        remaining = slugs - resolved.keys
        break if remaining.empty?

        Organization.where(column => remaining).pluck(column, :id).each do |slug, id|
          resolved[slug] ||= id
        end
      end

      eligible = eligible_organization_ids(resolved.values)
      resolved.select { |_slug, id| eligible.include?(id) }
    end

    def eligible_organization_ids(ids)
      published = Article.published.where("articles.organization_id = organizations.id")
      Organization.where(verified: true).or(Organization.where(published.arel.exists))
        .where(id: ids).where.not(id: @article.organization_id).ids.to_set
    end

    def collect_explicit_references(slugs_by_source, ids_by_slug)
      slugs_by_source.each_with_object({}) do |(source, slugs), references|
        slugs.each do |slug|
          id = ids_by_slug[slug]
          next unless id
          next if !references.key?(id) && references.size >= MAX_ORGANIZATIONS

          sources = (references[id] ||= [])
          sources << source unless sources.include?(source)
        end
      end
    end

    def add_verified_names(document, references)
      document.each_name_candidate do |candidate|
        @verified_org_names[candidate]&.each do |id|
          next if id == @article.organization_id
          next if !references.key?(id) && references.size >= MAX_ORGANIZATIONS

          sources = (references[id] ||= [])
          sources << "plain_text" unless sources.include?("plain_text")
        end
      end
    end
  end
end
