module EventsHelper
  DIRECTORY_TYPES = {
    nil => "stack-line",
    "meetup" => "group-2-line",
    "conference" => "organization",
    "live_stream" => "play",
    "challenge" => "small-medal",
    "takeover" => "lightning",
    "other" => "calendar"
  }.freeze

  EVENT_TYPE_ACCENTS = {
    "live_stream" => "calendar__accent--live_stream",
    "takeover" => "calendar__accent--takeover",
    "other" => "calendar__accent--other",
    "challenge" => "calendar__accent--challenge",
    "meetup" => "calendar__accent--meetup",
    "conference" => "calendar__accent--conference"
  }.freeze

  EVENT_PILL_CLASSES = {
    "digital" => "event-pill--digital",
    "live stream" => "event-pill--digital",
    "in-person" => "event-pill--in-person",
    "in person" => "event-pill--in-person",
    "challenge" => "event-pill--challenge",
    "takeover" => "event-pill--takeover",
    "meetup" => "event-pill--meetup",
    "conference" => "event-pill--conference"
  }.freeze

  SIDEBAR_CATEGORY_BY_TYPE = {
    "challenge" => :challenges,
    "live_stream" => :livestreams,
    "takeover" => :takeovers,
    "meetup" => :meetups,
    "conference" => :conferences
  }.freeze

  SIDEBAR_HEADING_I18N_KEYS = {
    %i[upcoming challenges] => "views.main.side.events.headings.upcoming_challenges",
    %i[live challenges] => "views.main.side.events.headings.live_challenges",
    %i[live_and_upcoming challenges] => "views.main.side.events.headings.live_and_upcoming_challenges",
    %i[upcoming livestreams] => "views.main.side.events.headings.upcoming_livestreams",
    %i[live livestreams] => "views.main.side.events.headings.live_livestreams",
    %i[live_and_upcoming livestreams] => "views.main.side.events.headings.live_and_upcoming_livestreams",
    %i[upcoming takeovers] => "views.main.side.events.headings.upcoming_takeovers",
    %i[live takeovers] => "views.main.side.events.headings.live_takeovers",
    %i[live_and_upcoming takeovers] => "views.main.side.events.headings.live_and_upcoming_takeovers",
    %i[upcoming meetups] => "views.main.side.events.headings.upcoming_meetups",
    %i[live meetups] => "views.main.side.events.headings.live_meetups",
    %i[live_and_upcoming meetups] => "views.main.side.events.headings.live_and_upcoming_meetups",
    %i[upcoming conferences] => "views.main.side.events.headings.upcoming_conferences",
    %i[live conferences] => "views.main.side.events.headings.live_conferences",
    %i[live_and_upcoming conferences] => "views.main.side.events.headings.live_and_upcoming_conferences",
    %i[upcoming events] => "views.main.side.events.headings.upcoming_events",
    %i[live events] => "views.main.side.events.headings.live_events",
    %i[live_and_upcoming events] => "views.main.side.events.headings.live_and_upcoming_events"
  }.freeze

  SIDEBAR_EVENT_TYPE_I18N_KEYS = {
    "challenge" => "views.main.side.events.types.challenge",
    "live_stream" => "views.main.side.events.types.live_stream",
    "takeover" => "views.main.side.events.types.takeover",
    "meetup" => "views.main.side.events.types.meetup",
    "conference" => "views.main.side.events.types.conference",
    "other" => "views.main.side.events.types.other"
  }.freeze

  ALLOWED_SIDEBAR_STREAM_HOSTS = %w[
    youtube.com
    youtu.be
    youtube-nocookie.com
    twitch.tv
    streamyard.com
  ].freeze

  def event_link_target(event)
    if event.delegate_to_page? && event.page.present?
      event.page.path
    else
      event_path(event.event_name_slug, event.event_variation_slug)
    end
  end

  def event_directory_path(type)
    case type
    when "meetup" then meetups_path
    when "conference" then conferences_path
    else events_path(type_of: type)
    end
  end

  def event_directory_links(calendar:, range: {})
    DIRECTORY_TYPES.map do |type, icon|
      path = calendar ? calendar_path(**range, type_of: type) : event_directory_path(type)
      { type: type, label: t("views.events.nav.#{type || 'all_events'}"), icon: icon, path: path }
    end
  end

  def calendar_range_header(range_start, range_end)
    return t("views.calendar.today") if range_start == range_end && range_start == Time.zone.today
    return l(range_start, format: "%a, %b %-d") if range_start == range_end

    if range_start.year == range_end.year && range_start.month == range_end.month
      "#{l(range_start, format: '%b %-d')} – #{l(range_end, format: '%-d')}"
    elsif range_start.year == range_end.year
      "#{l(range_start, format: '%b %-d')} – #{l(range_end, format: '%b %-d')}"
    else
      "#{l(range_start, format: '%b %-d, %Y')} – #{l(range_end, format: '%b %-d, %Y')}"
    end
  end

  def event_type_accent_class(event)
    EVENT_TYPE_ACCENTS.fetch(event.type_of.to_s, "calendar__accent--other")
  end

  def event_pill_class(event)
    EVENT_PILL_CLASSES.fetch(event.format_pill_label.downcase, "event-pill--default")
  end

  def event_location_label(event)
    event.data&.dig("location") || t("views.events.worldwide")
  end

  def event_format_label(event)
    return event.format_pill_label if event.data&.dig("format").present?

    (event.live_stream? ? t("views.events.digital") : sidebar_event_type_label(event)).upcase
  end

  def safe_event_url(url)
    value = url.to_s.strip
    return if value.blank?
    return value if value.start_with?("http://", "https://")
    return value if value.start_with?("/") && !value.start_with?("//")

    nil
  end

  def event_banner_image_url(event, width: 1600, fallback_to_cover: false)
    candidate = event.banner_image_url
    candidate = event.cover_image.presence&.url if candidate.blank? && fallback_to_cover
    raw_url = safe_event_url(candidate)
    return if raw_url.blank?

    optimized_image_url(raw_url, width: width, random_fallback: false)
  end

  def event_card_image_url(event, width: 640)
    candidate = event.cover_image.presence&.url || event.banner_image_url
    raw_url = safe_event_url(candidate)
    return if raw_url.blank?

    optimized_image_url(raw_url, width: width, random_fallback: false)
  end

  def event_host_path(event)
    if event.organization.present?
      event.organization.path
    elsif event.user.present?
      event.user.path
    end
  end

  def event_has_tabs?(showcase_page, nav_pages)
    showcase_page.present? || nav_pages.present?
  end

  def event_native_tab_label(event, has_showcase:)
    return t("views.events.pages.tabs.overview") unless has_showcase

    case event.type_of
    when "live_stream"
      t("views.events.pages.tabs.live_stream")
    when "challenge"
      t("views.events.pages.tabs.challenge_details")
    else
      t("views.events.pages.tabs.event_details")
    end
  end

  def event_breadcrumb_links(event)
    links = [[t("views.events.gathering.events"), events_path]]
    if event.challenge?
      links << [t("views.events.pages.breadcrumbs.challenges"), "/challenge"]
    elsif event.meetup?
      links << [t("views.events.gathering.meetups"), meetups_path]
    elsif event.conference?
      links << [t("views.events.gathering.conferences"), conferences_path]
    end
    links
  end

  def event_page_suffix(page)
    page.slug.to_s.split("/").last
  end

  def event_google_calendar_url(event)
    start_utc = event.start_time.utc.strftime("%Y%m%dT%H%M%SZ")
    end_utc = event.end_time.utc.strftime("%Y%m%dT%H%M%SZ")
    details = [event.description, app_url(event.path)].compact_blank.join("\n\n")
    query = {
      action: "TEMPLATE",
      text: event.title,
      dates: "#{start_utc}/#{end_utc}",
      details: details,
      location: event.location_display
    }.to_query
    "https://calendar.google.com/calendar/render?#{query}"
  end

  def event_duration_label(event)
    return "" if event.start_time.blank? || event.end_time.blank?

    total_minutes = ((event.end_time - event.start_time) / 60).round
    return "" unless total_minutes.positive?

    if total_minutes >= 24 * 60
      days = (total_minutes / (24.0 * 60)).ceil
      t("views.events.duration.days", count: days)
    elsif total_minutes >= 60
      hours = total_minutes / 60
      mins = total_minutes % 60
      if mins.positive?
        t("views.events.duration.hours_minutes", hours: hours, minutes: mins)
      else
        t("views.events.duration.hours", count: hours)
      end
    else
      t("views.events.duration.minutes", count: total_minutes)
    end
  end

  def event_time_slot_label(event, time_zone: nil)
    return "" if event.start_time.blank?

    zone = time_zone || event.time_zone
    start_in_zone = event.start_time.in_time_zone(zone)
    end_in_zone = event.end_time&.in_time_zone(zone)
    start_tz = start_in_zone.strftime("%Z")

    return "#{start_in_zone.strftime('%-I:%M %p')} #{start_tz}" if end_in_zone.blank?

    end_tz = end_in_zone.strftime("%Z")
    same_zone = start_tz == end_tz

    if start_in_zone.to_date == end_in_zone.to_date
      if same_zone
        "#{start_in_zone.strftime('%-I:%M %p')} – #{end_in_zone.strftime('%-I:%M %p')} #{start_tz}"
      else
        "#{start_in_zone.strftime('%-I:%M %p')} #{start_tz} – #{end_in_zone.strftime('%-I:%M %p')} #{end_tz}"
      end
    elsif same_zone
      "#{start_in_zone.strftime('%b %-d, %-I:%M %p')} – #{end_in_zone.strftime('%b %-d, %-I:%M %p')} #{start_tz}"
    else
      start_str = start_in_zone.strftime("%b %-d, %-I:%M %p")
      end_str = end_in_zone.strftime("%b %-d, %-I:%M %p")
      "#{start_str} #{start_tz} – #{end_str} #{end_tz}"
    end
  end

  def event_embed_stream_url(event, autoplay: true, muted: true)
    raw_url = event.primary_stream_url.to_s
    return "" if raw_url.blank?

    uri = URI.parse(raw_url)
    params = Rack::Utils.parse_query(uri.query)
    host = uri.host.to_s.downcase

    if host_matches_domain?(host, "youtube.com", "youtu.be")
      params["autoplay"] = autoplay ? "1" : "0"
      params["mute"] = "1" if muted
    elsif host_matches_domain?(host, "twitch.tv")
      params["autoplay"] = autoplay ? "true" : "false"
      params["muted"] = "true" if muted
    end

    uri.query = params.to_query.presence
    uri.to_s
  rescue URI::InvalidURIError
    raw_url
  end

  def host_matches_domain?(host, *domains)
    domains.any? { |domain| host == domain || host.end_with?(".#{domain}") }
  end

  # "10 Mar 09:00 – 11:00" for a same-day event; "10 Mar 09:00 – 18 Mar 17:00"
  # for a multi-day event, so the card shows both the start and end.
  def event_datetime_range(event)
    start_at = event.start_time
    end_at = event.end_time
    start_label = l(start_at, format: "%d %b %H:%M")
    return start_label if end_at.blank?

    end_format = start_at.to_date == end_at.to_date ? "%H:%M" : "%d %b %H:%M"
    "#{start_label} – #{l(end_at, format: end_format)}"
  end

  def sidebar_events_heading(events, now: Time.current)
    return t("views.main.side.events.headings.upcoming_events") if events.blank?

    status = sidebar_events_status(events, now)
    category = sidebar_events_category(events)
    key = SIDEBAR_HEADING_I18N_KEYS.fetch([status, category], "views.main.side.events.headings.upcoming_events")
    t(key)
  end

  def sidebar_event_type_label(event)
    key = SIDEBAR_EVENT_TYPE_I18N_KEYS.fetch(event.type_of.to_s, "views.main.side.events.types.other")
    t(key)
  end

  def sidebar_event_visual(event)
    banner_url = sidebar_event_image_url(event.banner_image.presence&.url || event.banner_image_url)
    return { url: banner_url, variant: :banner } if banner_url.present?

    cover_url = sidebar_event_image_url(event.cover_image.presence&.url)
    return { url: cover_url, variant: :cover } if cover_url.present?

    nil
  end

  def sidebar_event_stream_embed_url(event, parent_host: nil)
    return unless event.live_stream? && event.primary_stream_url.present?

    uri = URI.parse(event.primary_stream_url.to_s.strip)
    return unless uri.scheme == "https" && host_matches_domain?(uri.host.to_s.downcase, *ALLOWED_SIDEBAR_STREAM_HOSTS)

    embed_url = event_embed_stream_url(event, autoplay: true, muted: true)
    return if embed_url.blank?
    return embed_url if parent_host.blank?

    apply_twitch_parent_host(embed_url, parent_host)
  rescue URI::InvalidURIError
    nil
  end

  def sidebar_event_location(event)
    custom_location = event.data&.dig("location").presence || event.data&.dig(:location).presence
    return custom_location.to_s if custom_location.present?
    return event.location_display if event.meetup? || event.conference?

    nil
  end

  def sidebar_event_schedule_label(event, is_live: false)
    return "" if event.start_time.blank?

    zone = event.time_zone
    start_in_zone = event.start_time.in_time_zone(zone)
    end_in_zone = event.end_time&.in_time_zone(zone)

    if is_live
      if end_in_zone.present? && start_in_zone.to_date == end_in_zone.to_date
        event_time_slot_label(event, time_zone: zone)
      else
        event.formatted_date_range
      end
    else
      start_in_zone.strftime("%b %-d, %-I:%M %p %Z")
    end
  end

  private

  def sidebar_event_image_url(candidate)
    raw_url = safe_event_url(candidate)
    return if raw_url.blank?

    optimized_image_url(raw_url, width: 800, random_fallback: false)
  end

  def apply_twitch_parent_host(embed_url, parent_host)
    embed_uri = URI.parse(embed_url)
    return embed_url unless host_matches_domain?(embed_uri.host.to_s.downcase, "twitch.tv")

    normalized_host = parent_host.to_s.split(":").first.to_s.strip.downcase
    return embed_url if normalized_host.blank?

    params = Rack::Utils.parse_query(embed_uri.query)
    params["parent"] = normalized_host
    embed_uri.query = params.to_query.presence
    embed_uri.to_s
  end

  def sidebar_events_status(events, now)
    has_live = events.any? { |event| event.live?(now) }
    has_upcoming = events.any? { |event| !event.live?(now) }

    if has_live && has_upcoming
      :live_and_upcoming
    elsif has_live
      :live
    else
      :upcoming
    end
  end

  def sidebar_events_category(events)
    types = events.map { |event| event.type_of.to_s }.uniq
    return :events unless types.one?

    SIDEBAR_CATEGORY_BY_TYPE.fetch(types.first, :events)
  end
end
