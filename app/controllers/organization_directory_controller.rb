class OrganizationDirectoryController < ApplicationController
  BATCH_SIZE = 48
  SHOWCASE_METADATA_CACHE_KEY = "organization_directory/showcase_metadata".freeze
  SHOWCASE_METADATA_TTL = 2.minutes

  def index
    cursor = params[:continuation]
    if params.key?(:continuation)
      return head :bad_request unless cursor.is_a?(String)

      priority, id, name = cursor.split(":", 3)
      return head :bad_request unless priority&.match?(/\A-?[0-9]{1,9}\z/) && id&.match?(/\A[0-9]{1,18}\z/) && name.present?
    end

    cards_only = cursor && params[:mode] == "cards"
    showcase_list, rich_preview_list = cached_showcase_metadata
    @showcases = showcase_list.to_set
    @rich_previews = rich_preview_list.to_set
    verified = Organization.where(verified: true)
    auto_elevated = org_readme_globally_enabled? ? verified : verified.or(Organization.where(id: showcase_list))
    elevated = Organization.where(directory_featured: true).or(auto_elevated.where(directory_featured: nil))
    @status = params[:status].presence_in(%w[verified showcase]) || "all"
    base_scope = Organization.where(directory_priority: 0..)
    @query = params[:q].to_s.strip
    @category = params[:category].presence_in(Organization::DIRECTORY_CATEGORIES)
    if @query.present?
      term = "%#{Organization.sanitize_sql_like(@query)}%"
      base_scope = base_scope.where("name ILIKE :term OR slug ILIKE :term OR directory_intro ILIKE :term " \
                                    "OR summary ILIKE :term OR tag_line ILIKE :term", term: term)
    end
    scope = status_scope_for(base_scope, showcase_list)
    unless cards_only
      available = scope.where("cardinality(directory_categories) > 0").distinct.pluck(Arel.sql("unnest(directory_categories)"))
      @categories = Organization::DIRECTORY_CATEGORIES & (available + [@category])
      count_scope = @category ? base_scope.where("directory_categories @> ARRAY[?]::varchar[]", @category) : base_scope
      @counts = directory_status_counts(count_scope, showcase_list)
    end
    scope = scope.where("directory_categories @> ARRAY[?]::varchar[]", @category) if @category

    ordinary = scope.where.not(id: elevated.select(:id))
                    .order({ directory_priority: :desc }, Arel.sql("LOWER(name)"), :id)
    @ordinary_count = ordinary.count unless cards_only
    if cursor
      ordinary = ordinary.where(
        "directory_priority < :priority OR (directory_priority = :priority AND (LOWER(name), id) > (LOWER(:name), :id))",
        priority: priority.to_i, name: name, id: id.to_i,
      )
      @featured = []
    else
      @featured = scope.merge(elevated)
                       .order({ directory_priority: :desc }, Arel.sql("NULLIF(directory_intro, '') IS NULL"), Arel.sql("LOWER(name)"), :id)
                       .to_a
    end
    load_cards(ordinary)
    render partial: "more_cards" if cards_only
  end

  def preview
    org = Organization.find_by(slug: params[:slug])
    return head :not_found unless org
    return head :no_content unless FeatureFlag.enabled?(:org_readme, FeatureFlag::Actor[org])

    pages = org.ordered_pages
    main_page = pages.first
    return head :no_content unless main_page

    custom_preview = if custom_preview_eligible?(org)
                       org.pages.find_by(slug: "#{org.slug}/embed/preview", template: "embed_html")
                     end
    tabs = custom_preview ? [] : pages.where(show_in_navigation: true).limit(5).pluck(:title)
    set_cache_control_headers
    surrogate_keys = [org.record_key]
    if custom_preview
      surrogate_keys << "show-page-#{custom_preview.slug}"
      surrogate_keys << "embed-html-wrapper-#{Pages::EmbedHtmlWrapper.wrapper_digest}"
    end
    set_surrogate_key_header(surrogate_keys)
    render partial: "organization_directory/preview", layout: false,
           locals: { org: org, main_page: main_page, tabs: tabs, custom_preview: custom_preview }
  end

  private

  def org_readme_globally_enabled?
    Flipper[:org_readme].gate_values.boolean
  end

  def custom_preview_eligible?(org)
    return false unless org.can_serve_embed_pages?
    return true unless org_readme_globally_enabled?

    org.verified? || org.directory_featured? || org.fully_trusted?
  end

  def status_scope_for(base_scope, showcase_list)
    case @status
    when "showcase" then base_scope.where(id: showcase_list)
    when "verified" then base_scope.where(verified: true)
    else base_scope
    end
  end

  def cached_showcase_metadata
    Rails.cache.fetch(SHOWCASE_METADATA_CACHE_KEY, expires_in: SHOWCASE_METADATA_TTL) do
      compute_showcase_metadata
    end
  end

  def compute_showcase_metadata
    showcases = showcase_ids
    rich_previews = if showcases.empty?
                      []
                    else
                      scope = Page.joins(:organization)
                        .where(organization_id: showcases, template: "embed_html")
                        .where("pages.slug = organizations.slug || '/embed/preview'")
                      if org_readme_globally_enabled?
                        scope = scope.where(
                          "organizations.verified = TRUE OR organizations.directory_featured = TRUE " \
                          "OR organizations.fully_trusted = TRUE",
                        )
                      end
                      scope.distinct.pluck(:organization_id)
                    end
    [showcases, rich_previews]
  end

  def directory_status_counts(base_scope, showcase_list)
    count_all = Arel.sql("COUNT(*)")
    count_showcase = if showcase_list.empty?
                       Arel.sql("0")
                     else
                       Arel.sql(
                         ActiveRecord::Base.sanitize_sql_array(
                           ["COUNT(*) FILTER (WHERE organizations.id IN (?))", showcase_list],
                         ),
                       )
                     end
    count_verified = Arel.sql("COUNT(*) FILTER (WHERE organizations.verified = TRUE)")

    all_count, showcase_count, verified_count = base_scope.pick(count_all, count_showcase, count_verified)
    {
      all: all_count.to_i,
      showcase: showcase_count.to_i,
      verified: verified_count.to_i
    }
  end

  def showcase_ids
    owners = Page.non_embed_html.where.not(organization_id: nil).distinct
    flag = Flipper[:org_readme]
    gates = flag.gate_values
    unless gates.boolean
      if gates.percentage_of_actors.positive? || gates.percentage_of_time.positive? || gates.groups.any? || gates.expression
        return owners.pluck(:organization_id).select { |id| flag.enabled?(FeatureFlag::Actor[id]) }
      end

      actor_ids = gates.actors.grep(/\A[1-9]\d*\z/)
      return [] if actor_ids.empty?

      owners = owners.where(organization_id: actor_ids)
    end
    owners.pluck(:organization_id)
  end

  def load_cards(scope)
    @organizations = scope.limit(BATCH_SIZE + 1).to_a
    return unless @organizations.size > BATCH_SIZE

    @organizations.pop
    last = @organizations.last
    @continuation = "#{last.directory_priority}:#{last.id}:#{last.name}"
  end
end
