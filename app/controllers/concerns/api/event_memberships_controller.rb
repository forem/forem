module Api
  module EventMembershipsController
    extend ActiveSupport::Concern

    included do
      before_action :authenticate!, except: %i[index]
      before_action :evaluate_authentication, only: %i[index]
      before_action :set_event
      before_action :set_membership, only: %i[update destroy reorder]
    end

    def index
      include_drafts = admin_event_access?
      unless @event.published? || include_drafts
        return render json: { error: "Event not found" }, status: :not_found
      end

      prevent_caching if include_drafts
      render json: Events::ApiSerializer.serialize_memberships_payload(@event, include_drafts: include_drafts)
    end

    def create
      authorize Event
      attrs = membership_params
      child_event = Event.find_by(id: attrs[:child_event_id])

      missing = []
      membership = nil
      saved = false
      @event.with_lock do
        missing = EventPolicy.new(@user, @event).missing_sub_permissions(:manage_membership)
        next if missing.any? || child_event.nil?

        position = attrs[:position].presence || ((@event.child_event_memberships.maximum(:position) || -1) + 1)
        membership = @event.child_event_memberships.build(
          child_event: child_event,
          position: position,
          role: attrs[:role],
          featured: attrs.key?(:featured) ? attrs[:featured] : false,
        )
        saved = membership.save
      end

      return render_missing_sub_permissions(missing) if missing.any?
      return render json: { error: ["Child event not found"] }, status: :unprocessable_entity if child_event.nil?

      if saved
        log_membership_audit("api_event_membership_create", membership)
        render json: Events::ApiSerializer.serialize_membership(membership), status: :created
      else
        render json: { error: membership.errors.full_messages }, status: :unprocessable_entity
      end
    rescue ActiveRecord::RecordNotUnique
      render json: { error: [I18n.t("models.event_membership.already_member")] }, status: :unprocessable_entity
    end

    def update
      authorize Event
      missing = []
      updated = false
      @event.with_lock do
        missing = EventPolicy.new(@user, @event).missing_sub_permissions(:manage_membership)
        updated = @membership.update(membership_update_params) if missing.empty?
      end
      return render_missing_sub_permissions(missing) if missing.any?

      if updated
        log_membership_audit("api_event_membership_update", @membership)
        render json: Events::ApiSerializer.serialize_membership(@membership)
      else
        render json: { error: @membership.errors.full_messages }, status: :unprocessable_entity
      end
    end

    def destroy
      authorize Event
      child_event_id = @membership.child_event_id
      membership_id = @membership.id
      missing = []
      @event.with_lock do
        missing = EventPolicy.new(@user, @event).missing_sub_permissions(:manage_membership)
        @membership.destroy if missing.empty?
      end
      return render_missing_sub_permissions(missing) if missing.any?

      if @membership.destroyed?
        Audit::Logger.log(
          :admin_api,
          @user,
          {
            "action" => "api_event_membership_destroy",
            "event_id" => @event.id,
            "event_membership_id" => membership_id,
            "child_event_id" => child_event_id
          },
        )
      end
      head :no_content
    end

    def reorder
      authorize Event
      direction = params[:direction].to_s
      unless %w[up down].include?(direction)
        return render json: { error: ["Direction must be 'up' or 'down'"] }, status: :unprocessable_entity
      end

      missing = []
      reordered = false
      EventMembership.transaction do
        @event.lock!
        missing = EventPolicy.new(@user, @event).missing_sub_permissions(:manage_membership)
        reordered = reorder_membership(direction) if missing.empty?
      end
      return render_missing_sub_permissions(missing) if missing.any?

      if reordered
        Audit::Logger.log(
          :admin_api,
          @user,
          {
            "action" => "api_event_membership_reorder",
            "event_id" => @event.id,
            "event_membership_id" => @membership.id,
            "child_event_id" => @membership.child_event_id,
            "direction" => direction
          },
        )
      end

      render json: Events::ApiSerializer.serialize_memberships_payload(@event, include_drafts: true)
    end

    private

    def admin_event_access?
      @user&.administrative_access_to?(resource: Event) || false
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

    def log_membership_audit(action, membership)
      Audit::Logger.log(
        :admin_api,
        @user,
        {
          "action" => action,
          "event_id" => @event.id,
          "event_membership_id" => membership.id,
          "child_event_id" => membership.child_event_id
        },
      )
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
      @event = Event.find(params[:event_id])
    rescue ActiveRecord::RecordNotFound
      render json: { error: "Event not found" }, status: :not_found
    end

    def set_membership
      @membership = @event.child_event_memberships.includes(:child_event).find(params[:id])
    rescue ActiveRecord::RecordNotFound
      render json: { error: "Event membership not found" }, status: :not_found
    end

    def raw_membership_params
      params[:event_membership].is_a?(ActionController::Parameters) ? params.require(:event_membership) : params
    end

    def membership_params
      raw_membership_params.permit(:child_event_id, :position, :role, :featured)
    end

    def membership_update_params
      raw_membership_params.permit(:position, :role, :featured)
    end

    def reorder_membership(direction)
      ordered = @event.child_event_memberships.ordered.lock.to_a
      index = ordered.index { |item| item.id == @membership.id }
      return false unless index

      target_index = direction == "up" ? index - 1 : index + 1
      return false if target_index.negative? || target_index >= ordered.length

      ordered[index], ordered[target_index] = ordered[target_index], ordered[index]
      ordered.each_with_index do |item, pos|
        item.update_column(:position, pos) if item.position != pos
      end
      ActiveRecord.after_all_transactions_commit { @event.purge_hierarchy_edge_cache! }
      true
    end
  end
end
