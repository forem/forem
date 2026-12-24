module Admin
  class EventsController < Admin::ApplicationController
    layout "admin"

    helper_method :event_policy

    SHOW_PAGE_COLUMNS = %i[id title slug show_in_navigation template position created_at event_id].freeze
    SHOW_BILLBOARD_COLUMNS = %i[
      id name placement_area approved published render_mode isolate_content template processed_html
    ].freeze
    SHOW_RELATED_EVENT_COLUMNS = %i[
      id title type_of published start_time end_time bg_color_hex event_name_slug event_variation_slug
    ].freeze
    SHOW_SIGNUP_USER_COLUMNS = %i[id name username profile_image].freeze

    before_action :set_event, only: %i[show edit update destroy end_broadcast]

    def index
      @view_mode = params[:view] == "flat" ? "flat" : "hierarchy"
      @query = params[:q].to_s.strip
      @type_filter = params[:type_of].presence if Event.type_ofs.key?(params[:type_of].to_s)
      @status_filter = %w[published draft].include?(params[:status]) ? params[:status] : nil

      filtered_scope = build_filtered_scope
      is_filtered = @query.present? || @type_filter.present? || @status_filter.present?

      @hierarchy_tree = Events::HierarchyTree.new(
        scope: filtered_scope,
        page: params[:page],
        flat: @view_mode == "flat",
        filtered: is_filtered,
      )
      @events = @hierarchy_tree.roots.map(&:event)
    end

    def show
      load_show_event_signups if event_policy.can_view_signups?
      load_show_memberships
      load_show_pages
      load_show_organization
      @event_billboards = @event.billboards.select(*SHOW_BILLBOARD_COLUMNS).to_a
      @tagged_articles_count = @event.articles.count
      @available_sub_events = available_sub_event_candidates(@event)
    end

    def new
      fork_id = params[:fork_from_id] || params[:fork_from] || params[:fork_id]
      if fork_id.present?
        build_forked_event(Event.find(fork_id))
      else
        @event = Event.new
        prefill_from_parent_param
      end
      load_parent_event_options
    end

    def fork
      redirect_to new_admin_event_path(fork_from_id: params[:id])
    end

    def edit
      @selected_parent_event_ids = @event.parent_event_memberships.pluck(:parent_event_id)
      load_parent_event_options
    end

    def create
      @event = Event.new(event_params)
      parent_ids = extract_parent_event_ids
      saved, missing = save_new_event_with_parents(parent_ids)

      if missing.any?
        @selected_parent_event_ids = Array(parent_ids).filter_map { |id| id.to_i if id.present? }
        load_parent_event_options
        flash.now[:danger] = SubPermissions.missing_message(Event, missing)
        return render :new, status: :forbidden
      end

      if saved
        redirect_to admin_events_path, notice: I18n.t("admin.events_controller.created")
      else
        @selected_parent_event_ids = Array(parent_ids).filter_map { |id| id.to_i if id.present? }
        load_parent_event_options
        render :new, status: :unprocessable_entity
      end
    end

    def update
      parent_ids = extract_parent_event_ids
      saved, missing = update_event_with_parents(parent_ids)

      if missing.any?
        @selected_parent_event_ids = selected_parent_ids_for_form(parent_ids)
        load_parent_event_options
        flash.now[:danger] = SubPermissions.missing_message(Event, missing)
        return render :edit, status: :forbidden
      end

      if saved
        redirect_to admin_events_path, notice: I18n.t("admin.events_controller.updated")
      else
        @selected_parent_event_ids = selected_parent_ids_for_form(parent_ids)
        load_parent_event_options
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      missing = []
      @event.with_lock do
        missing = EventPolicy.new(current_user, @event).missing_sub_permissions(:destroy)
        @event.destroy if missing.empty?
      end
      if missing.any?
        return render plain: SubPermissions.missing_message(Event, missing), status: :forbidden
      end

      redirect_to admin_events_path, notice: I18n.t("admin.events_controller.destroyed")
    end

    def end_broadcast
      missing = []
      updated = false
      @event.with_lock do
        missing = EventPolicy.new(current_user, @event).missing_sub_permissions(:end_broadcast)
        updated = @event.update(broadcast_ended_at: Time.current) if missing.empty?
      end
      if missing.any?
        return render plain: SubPermissions.missing_message(Event, missing), status: :forbidden
      end

      if updated
        Events::ManageBroadcastBillboardsWorker.perform_async
        redirect_to admin_event_path(@event), notice: I18n.t("admin.events_controller.broadcast_ended")
      else
        redirect_to admin_event_path(@event), alert: I18n.t("admin.events_controller.broadcast_end_failed")
      end
    end

    private

    def event_policy
      @event_policy ||= EventPolicy.new(current_user, @event || Event)
    end

    def set_event
      @event = Event.find(params[:id])
    end

    def build_forked_event(original_event)
      @event = original_event.dup
      @event.broadcast_ended_at = nil
      @event.tag_list = original_event.tag_list
      parent_ids = original_event.parent_event_memberships.pluck(:parent_event_id)
      policy = EventPolicy.new(current_user, Event)

      unless policy.can_publish?
        @event.published = false
        parent_ids = Event.where(id: parent_ids, published: false).ids
      end
      unless policy.can_elevate?
        @event.elevated = false
        @event.priority_elevation = false
      end
      unless policy.can_broadcast?
        @event.broadcast_config = :no_broadcast
        @event.manual_broadcast_end = false
      end
      unless policy.can_manage_embed_pages?
        @event.delegate_to_page = false
        @event.page_id = nil
      end

      @selected_parent_event_ids = parent_ids
    end

    def build_filtered_scope
      scope = Event.all
      scope = scope.where(type_of: @type_filter) if @type_filter.present?
      scope = scope.where(published: @status_filter == "published") if @status_filter.present?

      if @query.present?
        escaped = ActiveRecord::Base.sanitize_sql_like(@query)
        pattern = "%#{escaped}%"
        scope = scope.where(
          "title ILIKE :q OR event_name_slug ILIKE :q OR event_variation_slug ILIKE :q",
          q: pattern,
        )
      end

      scope
    end

    def prefill_from_parent_param
      @selected_parent_event_ids = []
      return if params[:parent_event_id].blank?

      parent = Event.find_by(id: params[:parent_event_id])
      return unless parent

      @initial_parent_event = parent
      if !parent.published? || EventPolicy.new(current_user, Event).can_publish?
        @selected_parent_event_ids = [parent.id]
      end
      @event.event_name_slug = parent.event_name_slug
      @event.organization_id = parent.organization_id
      @event.bg_color_hex = parent.bg_color_hex
      @event.start_time = parent.start_time
      @event.end_time = [parent.start_time + 1.hour, parent.end_time].min
      @event.type_of = :live_stream
    end

    def load_parent_event_options
      excluded_ids = @event.persisted? ? [@event.id] + @event.descendant_event_ids : []
      scope = Event.select(:id, :title, :type_of, :start_time, :published).order(start_time: :desc, title: :asc)
      scope = scope.where.not(id: excluded_ids) if excluded_ids.any?
      @available_parent_events = scope.to_a
    end

    def available_sub_event_candidates(event)
      excluded_ids = [event.id] + @child_memberships.map(&:child_event_id) + event.ancestor_event_ids
      Event.select(:id, :title, :type_of, :start_time, :published)
        .where.not(id: excluded_ids)
        .order(start_time: :desc, title: :asc)
        .to_a
    end

    def load_show_event_signups
      @event_signups = @event.event_signups.order(created_at: :desc).page(params[:page]).per(50).load
      return if @event_signups.empty?

      ActiveRecord::Associations::Preloader.new(
        records: @event_signups,
        associations: :user,
        scope: User.select(*SHOW_SIGNUP_USER_COLUMNS),
      ).call
    end

    def load_show_memberships
      @child_memberships = @event.child_event_memberships.ordered.to_a
      @parent_memberships = @event.parent_event_memberships.ordered.to_a
      event_scope = Event.select(*SHOW_RELATED_EVENT_COLUMNS)

      if @child_memberships.any?
        ActiveRecord::Associations::Preloader.new(
          records: @child_memberships, associations: :child_event, scope: event_scope,
        ).call
      end
      return if @parent_memberships.empty?

      ActiveRecord::Associations::Preloader.new(
        records: @parent_memberships, associations: :parent_event, scope: event_scope,
      ).call
    end

    def load_show_pages
      pages = @event.pages.select(*SHOW_PAGE_COLUMNS).order(:position, :created_at, :id).to_a
      embed_pages, @event_markdown_pages = pages.partition(&:embed_html?)
      @event_embed_pages = embed_pages.sort_by { |page| [page.created_at, page.id] }
    end

    def load_show_organization
      return if @event.organization_id.blank?

      ActiveRecord::Associations::Preloader.new(
        records: [@event],
        associations: :organization,
        scope: Organization.select(:id, :name, :slug),
      ).call
    end

    def extract_parent_event_ids
      raw_event = params[:event]
      return unless raw_event.is_a?(ActionController::Parameters) && raw_event.key?(:parent_event_ids)

      Array(raw_event[:parent_event_ids]).compact_blank
    end

    def selected_parent_ids_for_form(parent_ids)
      if parent_ids.nil?
        @event.parent_event_memberships.pluck(:parent_event_id)
      else
        Array(parent_ids).filter_map { |id| id.to_i if id.present? }
      end
    end

    def save_new_event_with_parents(parent_ids)
      success = false
      missing = []
      Event.transaction do
        hierarchy_context = EventPolicy.hierarchy_context_for(@event, parent_ids: parent_ids)
        missing = EventPolicy.new(current_user, @event).missing_sub_permissions(:save, **hierarchy_context)
        raise ActiveRecord::Rollback if missing.any?
        raise ActiveRecord::Rollback unless @event.save

        if !parent_ids.nil? && !Events::SyncMemberships.sync_parents(@event, parent_ids)
          raise ActiveRecord::Rollback
        end

        success = true
      end
      [success, missing]
    end

    def update_event_with_parents(parent_ids)
      success = false
      missing = []
      @event.with_lock do
        @event.assign_attributes(event_params_for_update)
        hierarchy_context = EventPolicy.hierarchy_context_for(@event, parent_ids: parent_ids)
        missing = EventPolicy.new(current_user, @event).missing_sub_permissions(:save, **hierarchy_context)
        raise ActiveRecord::Rollback if missing.any?
        raise ActiveRecord::Rollback unless @event.save

        if !parent_ids.nil? && !Events::SyncMemberships.sync_parents(@event, parent_ids)
          raise ActiveRecord::Rollback
        end

        success = true
      end
      [success, missing]
    end

    def event_params_for_update
      permitted = event_params
      submitted_data = permitted[:data]
      return permitted unless submitted_data.is_a?(ActionController::Parameters) && @event.data.is_a?(Hash)

      permitted[:data] = ActionController::Parameters.new(@event.data.merge(submitted_data.to_h)).permit!
      permitted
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
        :start_time,
        :end_time,
        :type_of,
        :broadcast_config,
        :manual_broadcast_end,
        :user_id,
        :organization_id,
        :tag_list,
        :page_id,
        :delegate_to_page,
        :cover_image,
        :remove_cover_image,
        :banner_image,
        :remove_banner_image,
        :bg_color_hex,
        data: {},
      )
    end
  end
end
