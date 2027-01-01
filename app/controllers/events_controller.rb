class EventsController < ApplicationController
  EVENT_ARTICLES_LIMIT = 15
  EVENT_ARTICLES_MAX_PAGE = 1000
  EVENT_ARTICLES_DEFAULT_SORT = "popular".freeze
  EVENT_ARTICLES_SORTS = {
    "popular" => { hotness_score: :desc, published_at: :desc, id: :desc },
    "latest" => { published_at: :desc, id: :desc },
    "discussed" => { comments_count: :desc, published_at: :desc, id: :desc }
  }.freeze
  COMMUNITY_ARTICLES_LIMIT = 15
  PAST_LANDING_LIMIT = 12
  SIBLING_SESSIONS_LIMIT = 4
  private_constant :EVENT_ARTICLES_LIMIT, :EVENT_ARTICLES_MAX_PAGE, :EVENT_ARTICLES_SORTS,
                   :COMMUNITY_ARTICLES_LIMIT, :PAST_LANDING_LIMIT, :SIBLING_SESSIONS_LIMIT

  def index
    now = Time.current
    @my_schedule = params[:filter] == "mine" && user_signed_in?
    set_no_cache_header if @my_schedule

    scope = @my_schedule ? current_user.signed_up_events : Event
    @events = scope.published.includes(:page, :organization, :user)
      .where("end_time >= ?", now)
      .order(start_time: :asc)

    @active_type_of = params[:type_of].presence_in(Event.type_ofs.keys)
    @events = @events.where(type_of: @active_type_of) if @active_type_of

    if @my_schedule || @active_type_of
      # A member can sign up for a session without joining its parent event.
      @events = @events.to_a
      preload_parent_context(@events)
    else
      # Suppress sub-events only when a published parent is also still visible in this directory.
      @events = @events.top_level_active_published(now).to_a
    end

    preload_sub_event_summaries(@events)
  end

  def meetups
    render_type_landing(:meetup)
  end

  def conferences
    render_type_landing(:conference)
  end

  def show
    @event = find_event_by_slugs
    return handle_missing_event if @event.nil?

    @include_draft_hierarchy = current_user&.any_admin? || false
    raise ActionController::RoutingError, "Not Found" unless @event.published? || @include_draft_hierarchy

    if params[:page_suffix].blank? && @event.delegate_to_page? && @event.page.present?
      redirect_to @event.page.path
      return
    end

    load_event_pages
    load_event_hierarchy
    load_signed_up_event_ids
    return if render_event_custom_or_showcase_page

    render_native_event_view
  end

  private

  def find_event_by_slugs
    Event.find_by(
      event_name_slug: params[:event_name_slug],
      event_variation_slug: params[:event_variation_slug],
    )
  end

  def handle_missing_event
    raise ActiveRecord::RecordNotFound if params[:page_suffix].present?

    check_for_page_fallback
  end

  def render_native_event_view
    if @event.challenge?
      load_event_tagged_articles
      hydrate_status_articles_across(@event_articles)
      preload_story_card_associations(@event_articles)
      render "challenge"
      return
    end

    @speakers = @event.event_speakers.ordered.with_previews
    @speaker_roster = EventSpeaker.roster_for(@event) if @sub_event_schedule.any?

    load_event_articles
    render "gathering" if @event.meetup? || @event.conference?
  end

  def load_event_pages
    @event_pages = @event.ordered_pages.select do |page|
      FeatureFlag.accessible?(page.feature_flag_name, current_user)
    end
    @showcase_page = @event_pages.detect(&:event_showcase?)
    @event_nav_pages = @event_pages.select { |page| page.show_in_navigation? && page != @showcase_page }
  end

  def load_event_hierarchy
    @sub_event_schedule = @event.sub_event_schedule(include_drafts: @include_draft_hierarchy)

    @parent_memberships = @event.parent_event_memberships
      .ordered
      .includes(parent_event: %i[page organization])
      .select { |m| m.parent_event.present? && (@include_draft_hierarchy || m.parent_event.published?) }
    @parent_events = @parent_memberships.map(&:parent_event)

    load_sibling_sessions
  end

  def load_sibling_sessions
    @primary_parent_event = @parent_events.first
    @sibling_memberships = []
    return if @primary_parent_event.nil?

    now = Time.current
    parent_schedule = @primary_parent_event.sub_event_schedule(
      include_drafts: @include_draft_hierarchy,
      at: now,
    )
    candidates = (parent_schedule.live_memberships + parent_schedule.upcoming_memberships)
      .reject { |m| m.child_event_id == @event.id }
    @sibling_memberships = candidates.first(SIBLING_SESSIONS_LIMIT)
  end

  def load_signed_up_event_ids
    @signed_up_event_ids = Set.new
    return if current_user.blank?

    now = Time.current
    target_ids = []
    target_ids << @event.id if @event.end_time > now
    @sub_event_schedule.all_events.each do |sub_event|
      target_ids << sub_event.id if sub_event.end_time > now
    end
    return if target_ids.empty?

    @signed_up_event_ids = current_user.event_signups
      .where(event_id: target_ids.uniq)
      .pluck(:event_id)
      .to_set
  end

  def preload_sub_event_summaries(events)
    @sub_event_summaries = {}
    event_ids = events.map(&:id)
    return if event_ids.empty?

    now = Time.current
    memberships = EventMembership.where(parent_event_id: event_ids)
      .ordered
      .includes(:child_event)
      .to_a

    memberships.group_by(&:parent_event_id).each do |parent_id, list|
      published_children = list.filter_map { |m| m.child_event if m.child_event&.published? }
      next if published_children.empty?

      live_children = published_children.select { |child| child.live?(now) }
      @sub_event_summaries[parent_id] = {
        total_count: published_children.size,
        live_count: live_children.size,
        live_title: live_children.first&.title
      }
    end
  end

  def preload_parent_context(events)
    @parent_events_by_child_id = Hash.new { |h, k| h[k] = [] }
    event_ids = events.map(&:id)
    return if event_ids.empty?

    EventMembership.where(child_event_id: event_ids)
      .ordered
      .includes(:parent_event)
      .to_a
      .each do |membership|
        parent = membership.parent_event
        next unless parent&.published?

        @parent_events_by_child_id[membership.child_event_id] << parent
      end
  end

  def render_event_custom_or_showcase_page
    @event_page = resolve_requested_event_page
    return false unless @event_page

    set_surrogate_key_header @event.record_key, "show-page-#{@event_page.slug}"
    return true if redirect_to_page_target?(@event_page)

    render_page_content(@event_page, "page")
    true
  end

  def resolve_requested_event_page
    if params[:page_suffix].present?
      target_slug = @event.page_slug_for(params[:page_suffix])
      page = @event_pages.detect { |candidate| candidate.slug == target_slug }
      if page.nil? || !FeatureFlag.accessible?(page.feature_flag_name, current_user)
        raise ActiveRecord::RecordNotFound
      end

      return page
    end

    return unless @showcase_page.present? && params[:mode] != "overview"
    return unless FeatureFlag.accessible?(@showcase_page.feature_flag_name, current_user)

    @showcase_page
  end

  def redirect_to_page_target?(page)
    return false if page.redirect_to_url.blank?

    redirect_options = { status: :moved_permanently }
    redirect_options[:allow_other_host] = true if page.redirect_to_url.start_with?("http://", "https://")
    redirect_to page.redirect_to_url, **redirect_options
    true
  end

  def render_page_content(page, default_view)
    case page.template
    when "txt"
      render plain: page.processed_html, content_type: "text/plain"
    when "json"
      render json: page.body_json
    when "css"
      render plain: page.body_css, content_type: "text/css"
    else
      render default_view
    end
  end

  def load_event_tagged_articles
    @event_articles = []
    @event_articles_sort = EVENT_ARTICLES_DEFAULT_SORT
    @event_articles_mine = false
    @event_articles_page = 1
    @event_articles_has_next = false

    mine_requested = params[:filter] == "mine" && user_signed_in?
    set_private_no_cache_header if mine_requested
    return unless @event.articles_visible?

    @event_articles_sort = resolve_event_articles_sort
    @event_articles_mine = mine_requested
    @event_articles_page = page_number_param.clamp(1, EVENT_ARTICLES_MAX_PAGE)

    scope = @event.articles.published.minimal_feed_column_select
    scope = scope.where(user_id: current_user.id) if @event_articles_mine

    batch = scope
      .order(EVENT_ARTICLES_SORTS.fetch(@event_articles_sort))
      .offset((@event_articles_page - 1) * EVENT_ARTICLES_LIMIT)
      .limit(EVENT_ARTICLES_LIMIT + 1)
      .to_a

    @event_articles_has_next = @event_articles_page < EVENT_ARTICLES_MAX_PAGE && batch.size > EVENT_ARTICLES_LIMIT
    @event_articles = batch.first(EVENT_ARTICLES_LIMIT)
  end

  def resolve_event_articles_sort
    return EVENT_ARTICLES_DEFAULT_SORT unless params[:sort].is_a?(String)

    params[:sort].presence_in(EVENT_ARTICLES_SORTS.keys) || EVENT_ARTICLES_DEFAULT_SORT
  end

  def set_private_no_cache_header
    set_no_cache_header
    response.headers["Cache-Control"] = "private, no-cache, no-store"
    response.headers["Surrogate-Control"] = "no-store"
  end

  # Full-post story cards never read processed_html, so the main queries use
  # minimal_feed_column_select and only status (quickie) posts hydrate processed_html.
  def hydrate_status_articles_across(*article_lists)
    status_ids = article_lists.flatten.filter_map { |article| article.id if article.status? }.uniq
    return if status_ids.empty?

    hydrated_by_id = Article.limited_column_select.where(id: status_ids).index_by(&:id)
    article_lists.each do |list|
      list.map! { |article| hydrated_by_id[article.id] || article }
    end
  end

  def load_event_articles
    load_event_tagged_articles

    @primary_tag = @event.tags.select(:id, :name).first
    @tag_name = @primary_tag&.name
    articles = Article.published.minimal_feed_column_select
      .order(hotness_score: :desc)
      .limit(COMMUNITY_ARTICLES_LIMIT)
    articles = articles.cached_tagged_with(@tag_name) if @tag_name.present?
    articles = articles.where.not(id: @event_articles.map(&:id)) if @event_articles.any?
    @articles = articles.to_a

    hydrate_status_articles_across(@event_articles, @articles)
    preload_story_card_associations(@event_articles + @articles)
  end

  def preload_story_card_associations(articles)
    return if articles.empty?

    ActiveRecord::Associations::Preloader.new(
      records: articles, associations: :context_notes, scope: ContextNote.order(:id),
    ).call

    if !user_signed_in? || RequestStore.store[:custom_domain_org].present?
      org_articles = articles.select(&:organization_id)
      if org_articles.any?
        ActiveRecord::Associations::Preloader.new(
          records: org_articles, associations: :organization,
        ).call
      end
    end

    articles_with_reactions = articles.select { |article| article.public_reactions_count.to_i.positive? }
    Article.preload_reaction_counts_for_reactable(articles_with_reactions) if articles_with_reactions.any?
  end

  def render_type_landing(type_of)
    @event_type = type_of.to_s
    now = Time.current
    base_scope = Event.published.public_send(@event_type).includes(:page, :organization, :user)
    raw_page = params[:page].is_a?(String) ? params[:page].to_i : 1
    @past_page = [raw_page, 1].max
    @events = @past_page == 1 ? base_scope.where("end_time >= ?", now).order(start_time: :asc).to_a : []
    past_scope = base_scope.where("end_time < ?", now)
    @past_events_total = past_scope.count
    @past_total_pages = (@past_events_total.to_f / PAST_LANDING_LIMIT).ceil
    @past_events = if @past_page > @past_total_pages
                     []
                   else
                     past_scope.order(start_time: :desc, id: :desc).limit(PAST_LANDING_LIMIT)
                       .offset((@past_page - 1) * PAST_LANDING_LIMIT).to_a
                   end
    all_loaded = @events + @past_events
    preload_sub_event_summaries(all_loaded)
    preload_parent_context(all_loaded)
    render :landing
  end

  def check_for_page_fallback
    slug = "events/#{params[:event_name_slug]}/#{params[:event_variation_slug]}"
    subforem_pages = Page.from_subforem
    @page = subforem_pages.find_by(slug: slug)
    @page ||= Page.find_by(slug: slug) unless subforem_pages.where_clause.empty?

    raise ActiveRecord::RecordNotFound unless @page && FeatureFlag.accessible?(@page.feature_flag_name, current_user)

    if @page.event.present? && !(@page.event.published? || current_user&.any_admin?)
      raise ActionController::RoutingError, "Not Found"
    end

    set_surrogate_key_header "show-page-#{@page.slug}"
    return if redirect_to_page_target?(@page)

    render_page_content(@page, "pages/show")
  end
end
