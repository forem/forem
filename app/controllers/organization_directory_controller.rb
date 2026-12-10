class OrganizationDirectoryController < ApplicationController
  BATCH_SIZE = 48

  def index
    cursor = params[:continuation]
    if params.key?(:continuation)
      return head :bad_request unless cursor.is_a?(String)

      priority, id, name = cursor.split(":", 3)
      return head :bad_request unless priority&.match?(/\A-?[0-9]{1,9}\z/) && id&.match?(/\A[0-9]{1,18}\z/) && name.present?
    end

    cards_only = cursor && params[:mode] == "cards"
    @showcases = showcase_ids
    @rich_previews = Page.joins(:organization).where(organization_id: @showcases.to_a, template: "embed_html")
      .where("pages.slug = organizations.slug || '/embed/preview'")
      .distinct.pluck(:organization_id).to_set
    verified = Organization.where(verified: true)
    auto_elevated = verified.or(Organization.where(id: @showcases.to_a))
    elevated = Organization.where(directory_featured: true).or(auto_elevated.where(directory_featured: nil))
    @status = params[:status].presence_in(%w[verified showcase]) || "all"
    scope = Organization.where(directory_priority: 0..)
    @query = params[:q].to_s.strip
    @category = params[:category].presence_in(Organization::DIRECTORY_CATEGORIES)
    if @query.present?
      term = "%#{Organization.sanitize_sql_like(@query)}%"
      scope = scope.where("name ILIKE :term OR slug ILIKE :term OR directory_intro ILIKE :term " \
                          "OR summary ILIKE :term OR tag_line ILIKE :term", term: term)
    end
    status_scopes = {
      all: scope,
      showcase: scope.where(id: @showcases.to_a),
      verified: scope.where(verified: true)
    }
    scope = status_scopes.fetch(@status.to_sym)
    unless cards_only
      available = scope.where("cardinality(directory_categories) > 0").distinct.pluck(Arel.sql("unnest(directory_categories)"))
      @categories = Organization::DIRECTORY_CATEGORIES & (available + [@category])
      @counts = status_scopes.transform_values do |matches|
        (@category ? matches.where("directory_categories @> ARRAY[?]::varchar[]", @category) : matches).count
      end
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

    custom_preview = org.pages.find_by(slug: "#{org.slug}/embed/preview", template: "embed_html")
    tabs = custom_preview ? [] : pages.where(show_in_navigation: true).limit(5).pluck(:title)
    render partial: "organization_directory/preview", layout: false,
           locals: { org: org, main_page: main_page, tabs: tabs, custom_preview: custom_preview }
  end

  private

  def showcase_ids
    owners = Page.non_embed_html.where.not(organization_id: nil).distinct
    flag = Flipper[:org_readme]
    gates = flag.gate_values
    unless gates.boolean
      if gates.percentage_of_actors.positive? || gates.percentage_of_time.positive? || gates.groups.any? || gates.expression
        return owners.pluck(:organization_id).select { |id| flag.enabled?(FeatureFlag::Actor[id]) }.to_set
      end
      owners = owners.where(organization_id: gates.actors.grep(/\A[1-9]\d*\z/))
    end
    owners.pluck(:organization_id).to_set
  end

  def load_cards(scope)
    @organizations = scope.limit(BATCH_SIZE + 1).to_a
    return unless @organizations.size > BATCH_SIZE

    @organizations.pop
    last = @organizations.last
    @continuation = "#{last.directory_priority}:#{last.id}:#{last.name}"
  end
end
