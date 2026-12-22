class CalendarController < ApplicationController
  EVENTS_PER_PAGE = 12
  VALID_YEAR_RANGE = (2000..2100)
  AGENDA_COLUMNS = %i[
    id title type_of start_time end_time event_name_slug event_variation_slug
    delegate_to_page page_id organization_id user_id
  ].freeze
  # event_link_target only reads Page#path, so skip the page body/template columns.
  PAGE_LINK_COLUMNS = %i[id slug is_top_level_path].freeze
  private_constant :AGENDA_COLUMNS, :PAGE_LINK_COLUMNS

  def index
    @range_start, @range_end = calendar_range
    # The displayed month is driven by its own param so paging through months
    # with the nav arrows never clobbers the user's selected start/end range.
    @display_month = display_month
    @grid_start = @display_month.beginning_of_week(:sunday)
    @grid_end = @display_month.end_of_month.end_of_week(:sunday)

    grid_event_spans = grid_event_time_spans
    @event_day_set = event_days_from_spans(grid_event_spans, @grid_start, @grid_end)

    if range_has_events?(grid_event_spans)
      @events = published_events(@range_start, @range_end).select(AGENDA_COLUMNS).includes(:organization, :user)
        .order(start_time: :asc).page(params[:page]).per(EVENTS_PER_PAGE)
      @events_by_day = @events.group_by { |event| event.start_time.to_date }
      @events_total_pages = agenda_total_pages(grid_event_spans)
      preload_delegated_pages
      preload_parent_events
    else
      @events = Event.none.page(params[:page]).per(EVENTS_PER_PAGE)
      @events_total_pages = 0
      @events_by_day = {}
      @parent_events_by_child_id = {}
    end
    @user_signup_event_ids = signed_up_event_ids
  end

  private

  def public_markdown_filters
    super.except("start", "end", "month").merge(
      "start" => parse_date(params[:start])&.iso8601,
      "end" => parse_date(params[:end])&.iso8601,
      "month" => parse_month(params[:month])&.strftime("%Y-%m"),
    ).compact
  end

  def published_events(range_start, range_end)
    events = Event.published.where("end_time >= ? AND start_time <= ?",
                                   range_start.beginning_of_day, range_end.end_of_day)
    events = events.where(type_of: params[:type_of]) if valid_type?
    events
  end

  def preload_delegated_pages
    ActiveRecord::Associations::Preloader.new(
      records: @events.to_a.select(&:delegate_to_page?), associations: :page, scope: Page.select(PAGE_LINK_COLUMNS),
    ).call
  end

  def preload_parent_events
    @parent_events_by_child_id = Hash.new { |h, k| h[k] = [] }
    event_ids = @events.map(&:id)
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

  def range_in_grid?
    @range_start >= @grid_start && @range_end <= @grid_end
  end

  def range_has_events?(spans)
    unless range_in_grid?
      from = @range_start.beginning_of_day.utc
      to = @range_end.end_of_day.utc
      return spans.any? { |start_time, end_time| end_time >= from && start_time <= to }
    end

    return false if @event_day_set.empty?

    (@range_start..@range_end).any? { |day| @event_day_set.include?(day) }
  end

  # Avoid Kaminari's extra `SELECT COUNT(*)` in _pagination.html.erb using the
  # loaded page size on partial pages and cached spans on full pages.
  def agenda_total_pages(grid_event_spans)
    loaded = @events.to_a.size
    return @events.current_page == 1 ? 0 : @events.total_pages if loaded.zero?
    return @events.current_page if loaded < EVENTS_PER_PAGE

    from = @range_start.beginning_of_day.utc
    to = @range_end.end_of_day.utc
    total_count = grid_event_spans.count { |start_time, end_time| end_time >= from && start_time <= to }
    total_pages = (total_count.to_f / EVENTS_PER_PAGE).ceil
    total_pages <= @events.current_page ? @events.total_pages : total_pages
  end

  def grid_event_time_spans
    type_id = Event.type_ofs[params[:type_of]] if valid_type?
    grid_from = time_to_usec(@grid_start.beginning_of_day)
    grid_to = time_to_usec(@grid_end.end_of_day)
    range_from = time_to_usec(@range_start.beginning_of_day) unless range_in_grid?
    range_to = time_to_usec(@range_end.end_of_day) unless range_in_grid?
    flat = Event.published_time_spans
    spans = []
    0.step(flat.size - 3, 3) do |i|
      next if type_id && flat[i] != type_id

      s = flat[i + 1]
      e = flat[i + 2]
      next unless (e >= grid_from && s <= grid_to) || (range_from && e >= range_from && s <= range_to)

      spans << [Time.at(0, s, :usec, in: "UTC"), Time.at(0, e, :usec, in: "UTC")]
    end
    spans
  end

  def time_to_usec(time)
    (time.tv_sec * 1_000_000) + time.tv_usec
  end

  # Every day within the grid window that a published event covers (a multi-day
  # event dots each day it spans). The card itself shows the full start–end range.
  def event_days_from_spans(spans, range_start, range_end)
    event_days = Set.new
    spans.each do |start_time, end_time|
      start_date = [start_time.in_time_zone.to_date, range_start].max
      end_date = [end_time.in_time_zone.to_date, range_end].min
      (start_date..end_date).each { |day| event_days.add(day) }
    end
    event_days
  end

  def calendar_range
    start_date = parse_date(params[:start])
    end_date = parse_date(params[:end])
    @explicit_range = start_date.present? || end_date.present?

    if start_date.nil? && end_date.nil?
      today = Time.zone.today
      return [today.beginning_of_month, today.end_of_month]
    end

    start_date ||= end_date
    end_date ||= start_date
    start_date, end_date = end_date, start_date if end_date < start_date
    [start_date, end_date]
  end

  def parse_date(value)
    return if value.blank?

    date = Date.iso8601(value)
    date if VALID_YEAR_RANGE.cover?(date.year)
  rescue ArgumentError, TypeError
    nil
  end

  # The month shown in the grid; falls back to the selected range's month so a
  # fresh visit (or one with no month param) still lands on the right page.
  def display_month
    parse_month(params[:month]) || @range_start.beginning_of_month
  end

  def parse_month(value)
    return if value.blank?

    date = Date.strptime(value, "%Y-%m").beginning_of_month
    date if VALID_YEAR_RANGE.cover?(date.year)
  rescue ArgumentError, TypeError
    nil
  end

  def valid_type?
    params[:type_of].present? && Event.type_ofs.key?(params[:type_of])
  end

  def signed_up_event_ids
    return Set.new unless user_signed_in? && @events_by_day.any?

    EventSignup.where(user: current_user, event: @events.map(&:id)).pluck(:event_id).to_set
  end
end
