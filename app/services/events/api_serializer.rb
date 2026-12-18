module Events
  class ApiSerializer
    def self.serialize_collection(events, include_drafts: false, include_hierarchy: false, at: Time.current)
      new(include_drafts: include_drafts, at: at).serialize_collection(
        events, include_hierarchy: include_hierarchy
      )
    end

    def self.serialize_single(
      event,
      include_drafts: false,
      include_admin_details: false,
      include_signups_count: false,
      at: Time.current
    )
      new(include_drafts: include_drafts, at: at).serialize_single(
        event,
        include_admin_details: include_admin_details,
        include_signups_count: include_signups_count,
      )
    end

    def self.serialize_membership(membership, at: Time.current)
      new(include_drafts: true, at: at).serialize_membership(membership)
    end

    def self.serialize_memberships_payload(event, include_drafts: false, at: Time.current)
      new(include_drafts: include_drafts, at: at).serialize_memberships_payload(event)
    end

    def self.serialize_signups_payload(event, signups, page:, per_page:)
      {
        event_id: event.id,
        total_count: signups.total_count,
        page: page,
        per_page: per_page,
        signups: signups.map do |signup|
          user = signup.user
          {
            id: signup.id,
            user_id: signup.user_id,
            created_at: signup.created_at,
            notified_1_day_before: signup.notified_1_day_before,
            notified_1_hour_before: signup.notified_1_hour_before,
            user: if user
                    {
                      id: user.id,
                      name: user.name,
                      username: user.username,
                      profile_image: user.profile_image_url_for(length: 50)
                    }
                  end
          }
        end
      }
    end

    def self.serialize_billboards(billboards)
      billboards.map do |billboard|
        {
          id: billboard.id,
          event_id: billboard.event_id,
          name: billboard.name,
          placement_area: billboard.placement_area,
          approved: billboard.approved,
          published: billboard.published,
          render_mode: billboard.render_mode,
          isolate_content: billboard.isolate_content,
          template: billboard.template,
          special_behavior: billboard.special_behavior,
          processed_html: billboard.processed_html,
          created_at: billboard.created_at,
          updated_at: billboard.updated_at
        }
      end
    end

    def self.serialize_page(page)
      suffix = page.slug.to_s.split("/").last
      payload = page.as_json
      payload["slug_suffix"] = suffix
      payload["path"] = page.path
      payload["is_showcase"] = page.event_showcase?
      payload["is_embed"] = page.embed_html?
      payload["embed_url"] = URL.url("/#{page.slug}") if page.embed_html?
      payload
    end

    def initialize(include_drafts: false, at: Time.current)
      @include_drafts = include_drafts
      @at = at
    end

    def serialize_collection(events, include_hierarchy: false)
      event_list = events.to_a
      return [] if event_list.empty?

      ids = event_list.map(&:id)
      child_memberships_by_parent = load_memberships_by(:parent_event_id, ids)
      parent_memberships_by_child = load_memberships_by(:child_event_id, ids)

      related_ids = collect_related_ids(child_memberships_by_parent, parent_memberships_by_child)
      related_events_by_id = load_visible_related_events(related_ids)

      event_list.map do |event|
        child_memberships = visible_memberships(
          child_memberships_by_parent[event.id], related_events_by_id, :child_event_id
        )
        parent_memberships = visible_memberships(
          parent_memberships_by_child[event.id], related_events_by_id, :parent_event_id
        )

        payload = event.as_json
        payload["start_time"] = event.start_time.utc.iso8601(6)
        payload["end_time"] = event.end_time.utc.iso8601(6)
        payload["updated_at"] = event.updated_at.utc.iso8601(6)
        payload["banner_image_url"] = event.banner_image_url
        payload["social_image_url"] = event.social_image_url
        payload["parent_event_ids"] = parent_memberships.map(&:parent_event_id)
        payload["sub_event_ids"] = child_memberships.map(&:child_event_id)

        if include_hierarchy
          attach_hierarchy_details(payload, event, child_memberships, parent_memberships, related_events_by_id)
        end

        payload
      end
    end

    def serialize_single(event, include_admin_details: false, include_signups_count: false)
      payload = serialize_collection([event], include_hierarchy: true).first
      payload["speakers"] = serialize_speakers(event, include_admin_details: include_admin_details)
      if include_admin_details
        payload["body_markdown"] = event.body_markdown
        payload["pages_count"] = event.pages.count
        payload["billboards_count"] = event.billboards.count
        payload["tagged_articles_count"] = event.articles.count
        payload["signups_count"] = event.event_signups.count if include_signups_count
      end
      payload
    end

    def serialize_membership(membership)
      child = membership.child_event
      {
        id: membership.id,
        parent_event_id: membership.parent_event_id,
        child_event_id: membership.child_event_id,
        position: membership.position,
        role: membership.role,
        featured: membership.featured,
        created_at: membership.created_at,
        updated_at: membership.updated_at,
        child_event: child ? summarize_event(child) : nil
      }
    end

    def serialize_memberships_payload(event)
      schedule = event.sub_event_schedule(include_drafts: @include_drafts, at: @at)
      parent_memberships = event.parent_event_memberships
        .ordered
        .includes(:parent_event)
        .select { |m| m.parent_event.present? && (@include_drafts || m.parent_event.published?) }

      hero = schedule.hero_membership
      {
        event_id: event.id,
        hero_state: schedule.hero_state.to_s,
        hero_sub_event: hero ? serialize_sub_event_entry(hero, hero.child_event) : nil,
        live_sub_events: schedule.live_memberships.map { |m| serialize_sub_event_entry(m, m.child_event) },
        upcoming_sub_events: schedule.upcoming_memberships.map { |m| serialize_sub_event_entry(m, m.child_event) },
        past_sub_events: schedule.past_memberships.map { |m| serialize_sub_event_entry(m, m.child_event) },
        sub_events: schedule.memberships.map { |m| serialize_sub_event_entry(m, m.child_event) },
        parent_events: parent_memberships.map { |m| serialize_parent_event_entry(m, m.parent_event) }
      }
    end

    private

    def load_memberships_by(column, ids)
      EventMembership.where(column => ids).ordered.group_by(&column)
    end

    def collect_related_ids(child_by_parent, parent_by_child)
      ids = []
      child_by_parent.each_value { |list| list.each { |m| ids << m.child_event_id } }
      parent_by_child.each_value { |list| list.each { |m| ids << m.parent_event_id } }
      ids.uniq
    end

    def load_visible_related_events(ids)
      return {} if ids.empty?

      scope = Event.where(id: ids)
      scope = scope.published unless @include_drafts
      scope.index_by(&:id)
    end

    def visible_memberships(memberships, related_events_by_id, target_key)
      Array(memberships).select { |m| related_events_by_id.key?(m.public_send(target_key)) }
    end

    def attach_hierarchy_details(payload, event, child_memberships, parent_memberships, related_events_by_id)
      hydrated_children = child_memberships.map do |membership|
        membership.association(:child_event).target = related_events_by_id[membership.child_event_id]
        membership
      end

      schedule = event.sub_event_schedule(
        include_drafts: @include_drafts,
        at: @at,
        memberships: hydrated_children,
      )

      payload["parent_events"] = parent_memberships.map do |membership|
        serialize_parent_event_entry(membership, related_events_by_id[membership.parent_event_id])
      end
      payload["sub_events"] = hydrated_children.map do |membership|
        serialize_sub_event_entry(membership, related_events_by_id[membership.child_event_id])
      end
      hero = schedule.hero_membership
      payload["schedule"] = {
        hero_state: schedule.hero_state.to_s,
        hero_sub_event: hero ? serialize_sub_event_entry(hero, hero.child_event) : nil,
        live_count: schedule.live_count,
        upcoming_count: schedule.upcoming_count,
        past_count: schedule.past_count,
        total_count: schedule.total_count
      }
    end

    def serialize_sub_event_entry(membership, child_event)
      summarize_event(child_event).merge(
        membership_id: membership.id,
        position: membership.position,
        role: membership.role,
        featured: membership.featured,
      )
    end

    def serialize_parent_event_entry(membership, parent_event)
      summarize_event(parent_event).merge(
        membership_id: membership.id,
        position: membership.position,
        role: membership.role,
        featured: membership.featured,
      )
    end

    def summarize_event(event)
      {
        id: event.id,
        title: event.title,
        event_name_slug: event.event_name_slug,
        event_variation_slug: event.event_variation_slug,
        path: event.path,
        description: event.description,
        type_of: event.type_of,
        start_time: event.start_time,
        end_time: event.end_time,
        published: event.published,
        primary_stream_url: event.primary_stream_url,
        bg_color_hex: event.bg_color_hex,
        cover_image_url: event.cover_image.presence&.url,
        banner_image_url: event.banner_image_url,
        status: timing_status(event)
      }
    end

    def serialize_speakers(event, include_admin_details: false)
      event.event_speakers.ordered.includes(user: :roles).map do |speaker|
        raw_user = speaker.user
        visible_user = raw_user && !raw_user.spam? && !raw_user.suspended? ? raw_user : nil
        entry = {
          id: speaker.id,
          display_name: speaker.display_name,
          role: speaker.role,
          position: speaker.position,
          status: include_admin_details || visible_user ? speaker.status : "unclaimed",
          user_id: include_admin_details ? speaker.user_id : visible_user&.id,
          user: visible_user ? serialize_speaker_user(visible_user) : nil
        }
        if include_admin_details
          entry[:match_confidence] = speaker.match_confidence&.to_f
          entry[:source_speaker_key] = speaker.source_speaker_key
        end
        entry
      end
    end

    def serialize_speaker_user(user)
      {
        id: user.id,
        name: user.name,
        username: user.username,
        profile_image_90: user.profile_image_90
      }
    end

    def timing_status(event)
      return "live" if event.live?(@at)
      return "upcoming" if event.upcoming?(@at)

      "ended"
    end
  end
end
