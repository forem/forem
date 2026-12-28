class OrganizationDirectoryController < ApplicationController
  BATCH_SIZE = 48
  SHOWCASE_METADATA_CACHE_KEY = "organization_directory/showcase_metadata".freeze
  SHOWCASE_METADATA_TTL = 2.minutes
  PUBLIC_STATUSES = %w[verified showcase].freeze
  SIGNED_IN_STATUSES = %w[verified showcase following].freeze

  def index
    cursor = parse_cursor
    return head :bad_request if params.key?(:continuation) && cursor.nil?

    set_private_no_cache_headers if user_signed_in?
    @locale_param = request.path_parameters[:locale].presence_in(Constants::Settings::UserExperience::SUPPORTED_LOCALES)
    cards_only = cursor && params[:mode] == "cards"
    showcase_list, rich_preview_list = cached_showcase_metadata
    @showcases = showcase_list.to_set
    @rich_previews = rich_preview_list.to_set
    elevated = elevated_organizations_scope(showcase_list)
    @status = resolved_status
    base_scope = filtered_base_scope
    scope = status_scope_for(base_scope, showcase_list)
    load_directory_facets(base_scope, scope, showcase_list) unless cards_only
    scope = scope.where("directory_categories @> ARRAY[?]::varchar[]", @category) if @category

    ordinary = scope.where.not(id: elevated.select(:id))
      .order({ directory_priority: :desc }, Arel.sql("LOWER(name)"), :id)
    @ordinary_count = ordinary.count unless cards_only
    if cursor
      ordinary = apply_cursor(ordinary, *cursor)
      @featured = []
    else
      @featured = scope.merge(elevated)
        .order({ directory_priority: :desc }, Arel.sql("NULLIF(directory_intro, '') IS NULL"),
               Arel.sql("LOWER(name)"), :id)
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

  def set_private_no_cache_headers
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["Surrogate-Control"] = "no-store"
  end

  def parse_cursor
    cursor = params[:continuation]
    return unless cursor.is_a?(String)

    priority, id, name = cursor.split(":", 3)
    return unless priority&.match?(/\A-?[0-9]{1,9}\z/) && id&.match?(/\A[0-9]{1,18}\z/) && name.present?

    [priority.to_i, id.to_i, name]
  end

  def resolved_status
    allowed = user_signed_in? ? SIGNED_IN_STATUSES : PUBLIC_STATUSES
    params[:status].presence_in(allowed) || "all"
  end

  def elevated_organizations_scope(showcase_list)
    verified = Organization.where(verified: true)
    auto_elevated = org_readme_globally_enabled? ? verified : verified.or(Organization.where(id: showcase_list))
    Organization.where(directory_featured: true).or(auto_elevated.where(directory_featured: nil))
  end

  def filtered_base_scope
    base_scope = Organization.where(directory_priority: 0..)
    @query = params[:q].to_s.strip
    @category = params[:category].presence_in(Organization::DIRECTORY_CATEGORIES)
    return base_scope if @query.blank?

    term = "%#{Organization.sanitize_sql_like(@query)}%"
    base_scope.where("name ILIKE :term OR slug ILIKE :term OR directory_intro ILIKE :term " \
                     "OR summary ILIKE :term OR tag_line ILIKE :term", term: term)
  end

  def load_directory_facets(base_scope, scope, showcase_list)
    available = scope.where("cardinality(directory_categories) > 0").distinct
      .pluck(Arel.sql("unnest(directory_categories)"))
    @categories = Organization::DIRECTORY_CATEGORIES & (available + [@category])
    count_scope = @category ? base_scope.where("directory_categories @> ARRAY[?]::varchar[]", @category) : base_scope
    @counts = directory_status_counts(count_scope, showcase_list)
  end

  def apply_cursor(scope, priority, id, name)
    scope.where(
      "directory_priority < :priority OR " \
      "(directory_priority = :priority AND (LOWER(name), id) > (LOWER(:name), :id))",
      priority: priority, name: name, id: id,
    )
  end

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
    when "following" then followed_org_ids.empty? ? base_scope.none : base_scope.where(id: followed_org_ids)
    else base_scope
    end
  end

  def followed_org_ids
    return @followed_org_ids if defined?(@followed_org_ids)

    @followed_org_ids = if user_signed_in? && current_user.following_orgs_count.positive?
                          Follow.follower_organization(current_user.id)
                            .where(follower_type: "User", blocked: false)
                            .pluck(:followable_id)
                        else
                          []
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
    expressions = [
      Arel.sql("COUNT(*)"),
      id_filter_count_sql(showcase_list),
      Arel.sql("COUNT(*) FILTER (WHERE organizations.verified = TRUE)"),
    ]
    expressions << id_filter_count_sql(followed_org_ids) if user_signed_in?

    counts = Array(base_scope.pick(*expressions))
    result = {
      all: counts[0].to_i,
      showcase: counts[1].to_i,
      verified: counts[2].to_i
    }
    result[:following] = counts[3].to_i if user_signed_in?
    result
  end

  def id_filter_count_sql(ids)
    return Arel.sql("0") if ids.empty?

    Arel.sql(
      ActiveRecord::Base.sanitize_sql_array(
        ["COUNT(*) FILTER (WHERE organizations.id IN (?))", ids],
      ),
    )
  end

  def showcase_ids
    owners = Page.non_embed_html.where.not(organization_id: nil).distinct
    flag = Flipper[:org_readme]
    gates = flag.gate_values
    unless gates.boolean
      if gates.percentage_of_actors.positive? || gates.percentage_of_time.positive? ||
          gates.groups.any? || gates.expression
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
