module Api
  module EventsController
    extend ActiveSupport::Concern

    DEFAULT_PER_PAGE = 50
    SIGNUP_USER_COLUMNS = %i[id name username profile_image].freeze
    MEMBERSHIP_ALLOWED_KEYS = %w[child_event_id event_id id position role featured].freeze
    SPEAKER_ALLOWED_KEYS = %w[
      display_name name user_id role position status match_confidence source_speaker_key
    ].freeze
    BILLBOARD_COLUMNS = %i[
      id event_id name placement_area approved published render_mode isolate_content
      template special_behavior processed_html created_at updated_at
    ].freeze

    included do
      before_action :authenticate!, except: %i[index show]
      before_action :evaluate_authentication, only: %i[index show]
      before_action :set_event, only: %i[show update destroy fork_event end_broadcast signups billboards]
    end

    def index
      include_drafts = admin_event_access?
      prevent_caching if include_drafts

      @events = build_filtered_events_scope(include_drafts: include_drafts)
      @events = apply_hierarchy_filters(@events, include_drafts: include_drafts)
      return if performed?

      include_hierarchy = ActiveModel::Type::Boolean.new.cast(params[:include_hierarchy] || params[:members])

      # Serializing tag_list reads each event's taggings (acts-as-taggable-on's
      # custom context check), so preload them in one query instead of one per event.
      ordered_events = @events.includes(:taggings).order(created_at: :desc, id: :desc)
      ordered_events = apply_pagination(ordered_events)

      render json: Events::ApiSerializer.serialize_collection(
        ordered_events,
        include_drafts: include_drafts,
        include_hierarchy: include_hierarchy,
      )
    end

    def show
      include_drafts = admin_event_access?
      unless @event.published? || include_drafts
        return render json: { error: "Event not found" }, status: :not_found
      end

      prevent_caching if include_drafts

      render json: Events::ApiSerializer.serialize_single(
        @event,
        include_drafts: include_drafts,
        include_admin_details: include_drafts,
        include_signups_count: include_drafts && event_policy(@event).can_view_signups?,
      )
    end

    def create
      authorize Event
      membership_params = Events::MembershipParams.new(**extract_hierarchy_params)
      speaker_entries = extract_speaker_params
      @event = Event.new(event_params.except(:user_id))
      @event.user_id = @user.id if @event.user_id.blank?

      saved, missing = save_new_event_with_memberships(
        membership_params: membership_params, speaker_entries: speaker_entries,
      )
      return render_missing_sub_permissions(missing) if missing.any?

      if saved
        Audit::Logger.log(:admin_api, @user, { "action" => "api_event_create", "event_id" => @event.id })
        render json: serialize_admin_event(@event), status: :created
      else
        render json: { error: @event.errors.full_messages }, status: :unprocessable_entity
      end
    end

    def update
      authorize @event
      membership_params = Events::MembershipParams.new(**extract_hierarchy_params)
      speaker_entries = extract_speaker_params

      saved, missing = update_event_with_memberships(
        membership_params: membership_params, speaker_entries: speaker_entries,
      )
      return render_missing_sub_permissions(missing) if missing.any?

      if saved
        Audit::Logger.log(:admin_api, @user, { "action" => "api_event_update", "event_id" => @event.id })
        render json: serialize_admin_event(@event)
      else
        render json: { error: @event.errors.full_messages }, status: :unprocessable_entity
      end
    end

    def destroy
      authorize @event
      missing = []
      @event.with_lock do
        missing = event_policy(@event).missing_sub_permissions(:destroy)
        @event.destroy if missing.empty?
      end
      return render_missing_sub_permissions(missing) if missing.any?

      if @event.destroyed?
        Audit::Logger.log(:admin_api, @user, { "action" => "api_event_destroy", "event_id" => @event.id })
      end
      head :no_content
    end

    def fork_event
      authorize @event, :fork?
      forked, membership_params = build_forked_event
      speaker_entries = extract_speaker_params
      saved, missing = save_event_record_with_memberships(
        forked,
        membership_params: membership_params,
        speaker_entries: speaker_entries,
      )
      return render_missing_sub_permissions(missing) if missing.any?

      if saved
        Audit::Logger.log(
          :admin_api,
          @user,
          { "action" => "api_event_fork", "event_id" => forked.id, "source_event_id" => @event.id },
        )
        render json: serialize_admin_event(forked), status: :created
      else
        render json: { error: forked.errors.full_messages }, status: :unprocessable_entity
      end
    end

    def end_broadcast
      authorize @event, :end_broadcast?
      missing = []
      updated = false
      @event.with_lock do
        missing = event_policy(@event).missing_sub_permissions(:end_broadcast)
        updated = @event.update(broadcast_ended_at: Time.current) if missing.empty?
      end
      return render_missing_sub_permissions(missing) if missing.any?

      if updated
        Events::ManageBroadcastBillboardsWorker.perform_async
        Audit::Logger.log(:admin_api, @user, { "action" => "api_event_end_broadcast", "event_id" => @event.id })
        render json: serialize_admin_event(@event)
      else
        render json: { error: @event.errors.full_messages }, status: :unprocessable_entity
      end
    end

    def signups
      authorize @event, :signups?
      prevent_caching
      missing = event_policy(@event).missing_sub_permissions(:view_signups)
      return render_missing_sub_permissions(missing) if missing.any?

      page = [params.fetch(:page, 1).to_i, 1].max
      per_page = params.fetch(:per_page, 50).to_i.clamp(1, 200)
      event_signups = @event.event_signups.order(created_at: :desc).page(page).per(per_page).load
      if event_signups.any?
        ActiveRecord::Associations::Preloader.new(
          records: event_signups,
          associations: :user,
          scope: User.select(*SIGNUP_USER_COLUMNS),
        ).call
      end

      render json: Events::ApiSerializer.serialize_signups_payload(
        @event, event_signups, page: page, per_page: per_page
      )
    end

    def billboards
      authorize @event, :billboards?
      prevent_caching
      event_billboards = @event.billboards.select(*BILLBOARD_COLUMNS).order(:id).to_a
      render json: Events::ApiSerializer.serialize_billboards(event_billboards)
    end

    private

    def admin_event_access?
      @user&.administrative_access_to?(resource: Event) || false
    end

    def event_policy(event = @event)
      EventPolicy.new(@user, event)
    end

    def serialize_admin_event(event)
      Events::ApiSerializer.serialize_single(
        event,
        include_drafts: true,
        include_admin_details: true,
        include_signups_count: event_policy(event).can_view_signups?,
      )
    end

    def prevent_caching
      unset_cache_control_headers if respond_to?(:unset_cache_control_headers, true)
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["Surrogate-Control"] = "no-store"
    end

    def render_missing_sub_permissions(missing)
      prevent_caching
      render json: { error: SubPermissions.missing_message(Event, missing), status: 403 }, status: :forbidden
    end

    def build_filtered_events_scope(include_drafts:)
      scope = include_drafts ? Event.all : Event.published
      if params[:type_of].present? && Event.type_ofs.key?(params[:type_of])
        scope = scope.where(type_of: params[:type_of])
      end
      scope = apply_status_filter(scope, include_drafts: include_drafts)
      scope = apply_search_filter(scope)
      apply_attribute_filters(scope)
    end

    def apply_status_filter(scope, include_drafts:)
      case params[:status].to_s
      when "published"
        scope.where(published: true)
      when "draft"
        include_drafts ? scope.where(published: false) : scope.none
      else
        scope
      end
    end

    def apply_search_filter(scope)
      query = params[:q].to_s.strip
      return scope if query.blank?

      pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query)}%"
      scope.where("title ILIKE :q OR event_name_slug ILIKE :q OR event_variation_slug ILIKE :q", q: pattern)
    end

    def apply_attribute_filters(scope)
      boolean_type = ActiveModel::Type::Boolean.new
      org_id = params[:organization_id].to_s.strip
      scope = scope.where(organization_id: org_id.to_i) if org_id.match?(/\A[1-9]\d*\z/)
      scope = scope.where(elevated: boolean_type.cast(params[:elevated])) if params[:elevated].present?
      if params[:priority_elevation].present?
        scope = scope.where(priority_elevation: boolean_type.cast(params[:priority_elevation]))
      end
      scope
    end

    def apply_pagination(scope)
      page = [params.fetch(:page, 1).to_i, 1].max
      configured_max = ApplicationConfig["API_PER_PAGE_MAX"].to_i
      max_per_page = configured_max.positive? ? configured_max : 1000
      raw_per_page = params[:per_page].present? ? params[:per_page].to_i : DEFAULT_PER_PAGE
      per_page = raw_per_page.clamp(1, max_per_page)
      scope.page(page).per(per_page)
    end

    def apply_hierarchy_filters(scope, include_drafts:)
      if params[:parent_event_id].present?
        parent = Event.find_by(id: params[:parent_event_id])
        if parent.nil? || (!parent.published? && !include_drafts)
          render json: []
          return scope.none
        end

        scope = scope.where(id: EventMembership.where(parent_event_id: parent.id).select(:child_event_id))
      end

      if params[:child_event_id].present?
        child = Event.find_by(id: params[:child_event_id])
        if child.nil? || (!child.published? && !include_drafts)
          render json: []
          return scope.none
        end

        scope = scope.where(id: EventMembership.where(child_event_id: child.id).select(:parent_event_id))
      end

      if params[:scope] == "top_level" || ActiveModel::Type::Boolean.new.cast(params[:top_level])
        scope = include_drafts ? scope.top_level : scope.top_level_published
      end

      scope
    end

    def extract_hierarchy_params
      if request.content_mime_type&.json? && request.raw_post.present? && raw_json_event_hash?
        return extract_raw_json_hierarchy_params
      end

      event_hash = params[:event]
      return {} unless event_hash.is_a?(ActionController::Parameters)

      parent_ids = event_hash.key?(:parent_event_ids) ? Array.wrap(event_hash[:parent_event_ids]) : nil
      child_entries = if event_hash.key?(:sub_event_memberships)
                        sanitize_membership_entries(Array.wrap(event_hash[:sub_event_memberships]))
                      end
      child_ids = Array.wrap(event_hash[:sub_event_ids]) if child_entries.nil? && event_hash.key?(:sub_event_ids)
      { parent_ids: parent_ids, child_entries: child_entries, child_ids: child_ids }
    end

    def extract_raw_json_hierarchy_params
      event_json = parsed_raw_json_body["event"]
      unspecified = Events::MembershipParams::UNSPECIFIED
      {
        parent_ids: event_json.fetch("parent_event_ids", unspecified),
        child_entries: sanitize_membership_entries(event_json.fetch("sub_event_memberships", unspecified)),
        child_ids: event_json.fetch("sub_event_ids", unspecified),
        strict_json: true
      }
    end

    def sanitize_membership_entries(raw)
      return raw unless raw.is_a?(Array)

      raw.map do |entry|
        if entry.is_a?(ActionController::Parameters)
          MEMBERSHIP_ALLOWED_KEYS.each_with_object({}) do |key, hash|
            hash[key] = entry[key] if entry.key?(key)
          end
        elsif entry.is_a?(Hash)
          entry.stringify_keys.slice(*MEMBERSHIP_ALLOWED_KEYS)
        else
          entry
        end
      end
    end

    def extract_speaker_params
      if request.content_mime_type&.json? && request.raw_post.present?
        raw_speakers = extract_raw_json_speaker_params
        return sanitize_speaker_entries(raw_speakers) unless raw_speakers.equal?(Events::SyncSpeakers::UNSPECIFIED)
        return Events::SyncSpeakers::UNSPECIFIED if raw_json_event_hash?
      end

      event_hash = params[:event]
      unless event_hash.is_a?(ActionController::Parameters) && event_hash.key?(:speakers)
        return Events::SyncSpeakers::UNSPECIFIED
      end

      sanitize_speaker_entries(event_hash[:speakers])
    end

    def parsed_raw_json_body
      return @parsed_raw_json_body if defined?(@parsed_raw_json_body)

      @parsed_raw_json_body = JSON.parse(request.raw_post)
    rescue JSON::ParserError
      @parsed_raw_json_body = nil
    end

    def raw_json_event_hash?
      body = parsed_raw_json_body
      body.is_a?(Hash) && body["event"].is_a?(Hash)
    end

    def extract_raw_json_speaker_params
      return Events::SyncSpeakers::UNSPECIFIED unless raw_json_event_hash?

      event_json = parsed_raw_json_body["event"]
      return Events::SyncSpeakers::UNSPECIFIED unless event_json.key?("speakers")

      event_json["speakers"]
    end

    def sanitize_speaker_entries(raw)
      return raw unless raw.is_a?(Array)

      raw.map do |entry|
        if entry.is_a?(ActionController::Parameters)
          SPEAKER_ALLOWED_KEYS.each_with_object({}) do |key, hash|
            hash[key] = entry[key] if entry.key?(key)
          end
        elsif entry.is_a?(Hash)
          entry.stringify_keys.slice(*SPEAKER_ALLOWED_KEYS)
        else
          entry
        end
      end
    end

    def save_new_event_with_memberships(membership_params:, speaker_entries: Events::SyncSpeakers::UNSPECIFIED)
      save_event_record_with_memberships(
        @event, membership_params: membership_params, speaker_entries: speaker_entries
      )
    end

    def save_event_record_with_memberships(
      record, membership_params:, speaker_entries: Events::SyncSpeakers::UNSPECIFIED
    )
      success = false
      missing = []
      Event.transaction do
        hierarchy_context = EventPolicy.hierarchy_context_for(record, membership_params: membership_params)
        missing = event_policy(record).missing_sub_permissions(
          :save, **hierarchy_context, speakers_changed: !speaker_entries.equal?(Events::SyncSpeakers::UNSPECIFIED)
        )
        raise ActiveRecord::Rollback if missing.any?

        membership_params.add_errors_to(record)
        raise ActiveRecord::Rollback unless membership_params.valid?
        raise ActiveRecord::Rollback unless record.save

        unless Events::SyncMemberships.sync_both(record, membership_params: membership_params)
          raise ActiveRecord::Rollback
        end
        raise ActiveRecord::Rollback unless Events::SyncSpeakers.call(record, speaker_entries)

        success = true
      end
      [success, missing]
    end

    def update_event_with_memberships(membership_params:, speaker_entries: Events::SyncSpeakers::UNSPECIFIED)
      success = false
      missing = []
      @event.with_lock do
        # Prevents arbitrary user hijacking via parameters:
        @event.assign_attributes(event_params.except(:user_id))
        hierarchy_context = EventPolicy.hierarchy_context_for(@event, membership_params: membership_params)
        missing = event_policy(@event).missing_sub_permissions(
          :save, **hierarchy_context, speakers_changed: !speaker_entries.equal?(Events::SyncSpeakers::UNSPECIFIED)
        )
        raise ActiveRecord::Rollback if missing.any?

        membership_params.add_errors_to(@event)
        raise ActiveRecord::Rollback unless membership_params.valid?
        raise ActiveRecord::Rollback unless @event.save

        unless Events::SyncMemberships.sync_both(@event, membership_params: membership_params)
          raise ActiveRecord::Rollback
        end
        raise ActiveRecord::Rollback unless Events::SyncSpeakers.call(@event, speaker_entries)

        success = true
      end
      [success, missing]
    end

    def build_forked_event
      forked = @event.dup
      forked.user_id = @user.id
      forked.published = false
      forked.broadcast_ended_at = nil
      forked.tag_list = @event.tag_list

      policy = EventPolicy.new(@user, Event)
      clear_restricted_fork_fields(forked, policy)

      overrides = params[:event].is_a?(ActionController::Parameters) ? event_params.except(:user_id) : {}
      forked.assign_attributes(overrides)
      if overrides[:event_variation_slug].blank?
        forked.event_variation_slug = generate_unique_variation_slug(
          forked.event_name_slug, @event.event_variation_slug
        )
      end

      hierarchy_params = extract_hierarchy_params
      parent_ids = hierarchy_params[:parent_ids]
      parents_omitted = parent_ids.equal?(Events::MembershipParams::UNSPECIFIED) ||
        (!hierarchy_params[:strict_json] && parent_ids.nil?)
      if parents_omitted
        original_parent_ids = @event.parent_event_memberships.pluck(:parent_event_id)
        hierarchy_params[:parent_ids] = if policy.can_publish?
                                          original_parent_ids
                                        else
                                          Event.where(id: original_parent_ids, published: false).ids
                                        end
      end

      [forked, Events::MembershipParams.new(**hierarchy_params)]
    end

    def clear_restricted_fork_fields(forked, policy)
      unless policy.can_elevate?
        forked.elevated = false
        forked.priority_elevation = false
      end
      unless policy.can_broadcast?
        forked.broadcast_config = :no_broadcast
        forked.manual_broadcast_end = false
      end
      return if policy.can_manage_embed_pages?

      forked.delegate_to_page = false
      forked.page_id = nil
    end

    def generate_unique_variation_slug(event_name_slug, base_variation)
      clean_base = base_variation.to_s.downcase.gsub(/[^a-z0-9\-]/, "-").squeeze("-").gsub(/\A-+|-+\z/, "")
      clean_base = "event" if clean_base.blank?
      candidate = "#{clean_base}-copy"
      counter = 2
      while Event.exists?(
        ["LOWER(event_name_slug) = ? AND LOWER(event_variation_slug) = ?",
         event_name_slug.to_s.downcase, candidate.downcase],
      )
        candidate = "#{clean_base}-copy-#{counter}"
        counter += 1
      end
      candidate
    end

    def evaluate_authentication
      return unless request.headers["api-key"].present? || delegated_bearer_present?

      authenticate!
    end

    def delegated_bearer_present?
      Rails.application.config.x.delegated_access.enabled &&
        request.authorization&.match?(/\bBearer\b/i)
    end

    def set_event
      @event = Event.find(params[:id])
    rescue ActiveRecord::RecordNotFound
      render json: { error: "Event not found" }, status: :not_found
    end

    def event_params
      params.require(:event).permit(
        :title,
        :event_name_slug,
        :event_variation_slug,
        :description,
        :body_markdown,
        :full_details,
        :primary_stream_url,
        :published,
        :elevated,
        :priority_elevation,
        :allow_articles,
        :broadcast_config,
        :manual_broadcast_end,
        :bg_color_hex,
        :page_id,
        :delegate_to_page,
        :start_time,
        :end_time,
        :type_of,
        :user_id,
        :organization_id,
        :cover_image,
        :remove_cover_image,
        :banner_image,
        :remove_banner_image,
        :tag_list,
        data: {},
      )
    end
  end
end
