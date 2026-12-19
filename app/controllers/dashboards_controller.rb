# @note The actions of this class are overloaded with three concerns:
#
#       - the current user
#       - a given user
#       - a given organization
#
#       The implementation details are such that things silently "fallback" to the current user's
#       information.  This fallback happens when we have quasi-policy checks say the current user
#       can't access the given user or given organization.
#
#       [@jeremyf] I'm including these notes for future refactors, as I've spent time trying to
#       improve legibility of the code but there are logical assumptions that require revisiting
#       (hence https://github.com/forem/forem/issues/16931).
class DashboardsController < ApplicationController
  before_action :set_no_cache_header
  before_action :authenticate_user!

  layout false, only: :sidebar

  LIMIT_PER_PAGE_DEFAULT = 80
  LIMIT_PER_PAGE_MAX = 1000
  ARTICLES_PER_PAGE = 25
  GEM_SECTIONS = %w[received given].freeze
  POST_FILTERS = %w[published draft scheduled].freeze
  # Dashboard article rows never render article bodies, vectors, or cached author blobs;
  # omit TOASTed/heavy columns to avoid detoasting and transferring them over the wire.
  UNRENDERED_ARTICLE_COLUMNS = %w[
    body_markdown body_html processed_html reading_list_document
    semantic_embedding ai_summary private_submission_data
    cached_user cached_organization
  ].freeze

  def show
    fetch_and_authorize_user
    not_authorized if params[:org_id] && !(@user.org_admin?(params[:org_id]) || @user.any_admin?)

    if params[:which] == "organization" && params[:org_id]
      @organization = @user.admin_organizations.find(params[:org_id])
      articles = @organization.articles.from_subforem
    else
      unless policy(Article).has_existing_articles_or_can_create_new_ones?
        return redirect_to dashboard_following_tags_path
      end

      articles = @user.articles.from_subforem
      articles = params[:state] == "status" ? articles.statuses : articles.full_posts
    end

    # Resolve permissions and the subforem identically for both requests.
    # Totals are independent of search, sort, archive filter and pagination.
    if request.format.json?
      return render json: Dashboards::Metrics.new(current_user).overview(articles, own_posts: personal_posts?)
    end

    articles = filter_dashboard_articles(articles)

    @query = params[:q].strip.presence if params[:q].is_a?(String)
    articles = articles.where("articles.title ILIKE ?", "%#{Article.sanitize_sql_like(@query)}%") if @query
    @articles = sort_dashboard_articles(articles)
      .select(Article.column_names - UNRENDERED_ARTICLE_COLUMNS)
      .includes(:collection, :organization)
      .page(page_number_param)
      .per(ARTICLES_PER_PAGE)
      .load
  end

  # Keep the two HTML variants available to clients with a pre-deploy page.
  def sidebar
    @counts = Dashboards::Metrics.new(current_user).counts
    return render json: { counts: @counts } if request.format.json?

    @action = params[:state]
  end

  def following_tags
    fetch_and_authorize_user
    render_follows(follows_for_tag(order_by: :points, explicit_points: (0...)))
  end

  def hidden_tags
    fetch_and_authorize_user
    render_follows(follows_for_tag(order_by: :explicit_points, explicit_points: (...0)))
  end

  def following_users
    fetch_and_authorize_user
    render_follows(follows_for("User"))
  end

  def following_organizations
    fetch_and_authorize_user
    render_follows(follows_for("Organization"))
  end

  def following_podcasts
    fetch_and_authorize_user
    render_follows(follows_for("Podcast"))
  end

  def followers
    fetch_and_authorize_user
    # Filtering blocked follows aligns with the followable/blocked/created_at index.
    render_follows(Follow.non_suspended("User", @user.id)
      .where(blocked: false).includes(:follower).order(created_at: :desc))
  end

  def analytics
    @user_or_org = if params[:org_id]
                     Organization.find(params[:org_id])
                   else
                     current_user
                   end
    authorize(@user_or_org, :analytics?)
    @organizations = current_user.member_organizations
  end

  def subscriptions
    fetch_and_authorize_user
    set_source
    authorize @source
    @subscriptions = @source.user_subscriptions
      .includes(:subscriber).order(created_at: :desc).page(params[:page]).per(100)
  end

  def gems
    return head :not_found unless FeatureFlag.enabled?(:community_favorites)

    fetch_and_authorize_user
    # Fastly forwards filter and source_id. Accept the original parameter
    # names as well for existing bookmarks on self-hosted Forems.
    section = params[:filter].presence || params[:section]
    @section = GEM_SECTIONS.include?(section) ? section : "received"
    @gem_balance = @user.favorite_allowance_for_client
    filter = @section == "given" ? { user: @user } : { author: @user }
    @favorited = Favorites::Fetch.call(**filter, page: params[:page])
  end

  def feed_imports
    fetch_and_authorize_user
    load_feed_sources
    return if @feed_sources.empty?

    source_id = params[:source_id].presence || params[:feed_source_id]
    @selected_source = @feed_sources.detect { |source| source.id.to_s == source_id } if source_id.present?
    @feed_status = @selected_source&.status || (%w[failing degraded] & @feed_sources.map(&:status)).first
    logs = @user.feed_import_logs
    logs = logs.for_feed_source(@selected_source.id) if @selected_source

    @feed_import_logs = logs
      .notable
      .recent
      .includes(:feed_source, :import_items)
      .page(params[:page])
      .per(ARTICLES_PER_PAGE)
      .load

    # The history only links to a post or its editor. Avoid loading full
    # article bodies and embeddings for every item in the import history.
    article_ids = @feed_import_logs.flat_map(&:import_items).filter_map(&:article_id)
    @imported_articles = Article.where(id: article_ids).select(:id, :path, :published).index_by(&:id)
    @routine_logs = logs.routine.recent.includes(:feed_source).limit(20).load
    @routine_logs_count = @routine_logs.size < 20 ? @routine_logs.size : logs.routine.count

    totals = logs.pick(
      Arel.sql("COALESCE(SUM(items_imported), 0)"),
      Arel.sql("COALESCE(SUM(items_skipped), 0)"),
      Arel.sql("COALESCE(SUM(items_failed), 0)"),
    )
    @feed_totals = %i[imported skipped failed].zip(totals).to_h
  end

  private

  def personal_posts?
    !@organization && @user == current_user && params[:state] != "status"
  end

  def filter_dashboard_articles(articles)
    filter = params[:filter].downcase if params[:filter].is_a?(String)
    unless @organization
      @show_archived = filter == "archived"
      @has_archived_articles = @show_archived || articles.exists?(archived: true)
      articles = articles.where(archived: @show_archived)
    end

    @post_filter = filter if !@show_archived && POST_FILTERS.include?(filter)
    return articles unless @post_filter

    articles = articles.where(archived: false) if @organization
    case @post_filter
    when "published"
      articles.published
    when "draft"
      articles.unpublished
    when "scheduled"
      articles.where(published: true).where("articles.published_at > ?", Time.current)
    end
  end

  def sort_dashboard_articles(articles)
    @sort = params[:sort].presence if params[:sort].is_a?(String)
    kind, dir = @sort&.split("-")
    if kind == "published" && @post_filter == "draft"
      @sort = nil
    elsif kind == "published"
      direction = dir == "asc" ? :asc : :desc
      @sort = "published-#{direction}"
      return articles.order(published_at: direction) if @post_filter == "scheduled"
    end

    articles.sorting(@sort)
  end

  def load_feed_sources
    @feed_sources = @user.feed_sources.includes(:organization, :author).order(:created_at).load
    @user_organizations = @user.organizations.merge(OrganizationMembership.active).load
    admin_org_ids = OrganizationMembership
      .where(user_id: @user.id, type_of_user: "admin")
      .pluck(:organization_id)
    @org_members_by_org = OrganizationMembership
      .where(organization_id: admin_org_ids)
      .where.not(type_of_user: "pending")
      .includes(:user)
      .group_by(&:organization_id)
      .transform_values { |memberships| memberships.map(&:user) }
  end

  # A single ordering and server-rendered card template for every batch. Look
  # ahead one record instead of counting all follows or polling an empty page.
  def render_follows(scope)
    @per_page = follows_limit
    offset = params[:offset].to_s.to_i.clamp(0, 2_147_483_647)
    batch = scope.order(id: :desc).offset(offset).limit(@per_page + 1).to_a
    @follows = batch.first(@per_page)
    @next_offset = offset + @per_page if batch.size > @per_page

    if params[:mode] == "list"
      render partial: "follow_list"
    else
      render :follows
    end
  end

  def follows_for(type)
    @user.follows_by_type(type).order(follows_order(:created_at)).includes(:followable)
  end

  def follows_for_tag(order_by:, explicit_points:)
    @user.follows_by_type("ActsAsTaggableOn::Tag").order(follows_order(order_by))
      .where(explicit_points: explicit_points).includes(:followable)
  end

  # Express `created_at` ordering as `(follows.created_at + INTERVAL '0 seconds') DESC`
  # so Postgres drives `follower_id` lookups via `fk_follows` instead of walking
  # `index_follows_on_created_at` backwards across the full `follows` table.
  def follows_order(order_by)
    return Arel.sql("(follows.created_at + INTERVAL '0 seconds') DESC") if order_by == :created_at

    { order_by => :desc }
  end

  def set_source
    source_type = UserSubscription::ALLOWED_TYPES.detect { |allowed_type| allowed_type == params[:source_type] }

    not_found unless source_type

    source = source_type.constantize.find_by(id: params[:source_id])
    @source = source || not_found
  end

  def fetch_and_authorize_user
    @user = if params[:username] && current_user.any_admin?
              User.find_by!(username: params[:username])
            else
              current_user
            end
    authorize @user, :dashboard_show?
  end

  def follows_limit(default: LIMIT_PER_PAGE_DEFAULT, max: LIMIT_PER_PAGE_MAX)
    return default unless params[:per_page].is_a?(String) && params[:per_page].to_i.positive?

    [params[:per_page].to_i, max].min
  end
end
