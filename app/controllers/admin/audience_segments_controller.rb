module Admin
  class AudienceSegmentsController < Admin::ApplicationController
    layout "admin"

    before_action :set_audience_segment, except: %i[index new create]
    before_action :require_reviewable_draft, only: %i[review approve]
    before_action :disallow_modifying_protected_segments,
                  only: %i[edit update destroy add_users remove_user remove_users]
    before_action :require_legacy_membership_editor, only: %i[add_users remove_user remove_users]
    rescue_from ActiveRecord::RecordInvalid, with: :report_segment_error
    helper_method :drafts_enabled?

    def index
      @audience_segments = AudienceSegment.manual.including_user_counts.order(created_at: :desc)

      if params[:search].present?
        @audience_segments = @audience_segments.where("name ILIKE ?", "%#{params[:search].strip}%")
      end

      @audience_segments = @audience_segments.page(params[:page] || 1).per(20)
      segment_ids = @audience_segments.map(&:id)
      @email_counts = if segment_ids.any?
                        Email.where(audience_segment_id: segment_ids).group(:audience_segment_id).count
                      else
                        {}
                      end
      @system_segments = AudienceSegment.system_segments_with_cached_counts
    end

    def show
      return render :review unless @audience_segment.legacy?

      @segmented_users_scope = @audience_segment.segmented_users.preload(:user)

      if params[:search].present?
        search_term = "%#{params[:search].strip.downcase}%"
        @segmented_users_scope = @segmented_users_scope.joins(:user).where(
          "LOWER(users.username) LIKE :term OR LOWER(users.name) LIKE :term OR LOWER(users.email) LIKE :term",
          term: search_term,
        )
      end

      @segmented_users = @segmented_users_scope.order("segmented_users.created_at DESC")
        .page(params[:page] || 1)
        .per(25)
      @audience_segment.user_count = @segmented_users.total_count if params[:search].blank?
      @active_user_queries = active_user_queries_options
      @linked_emails = @audience_segment.emails
        .select(:id, :subject, :status, :type_of, :audience_segment_id)
        .order(id: :desc)
        .load
    end

    def new
      @audience_segment = AudienceSegment.new(type_of: :manual)
      @audience_segment.review_state = :draft if drafts_enabled?
      @active_user_queries = active_user_queries_options
    end

    def edit; end

    def create
      @audience_segment = AudienceSegment.new(audience_segment_params)
      @audience_segment.type_of = :manual
      @audience_segment.review_state = :draft if drafts_enabled?
      return head :not_found if params[:create_draft].present? && !@audience_segment.draft?

      if @audience_segment.draft? && membership_inputs?
        @audience_segment.errors.add(:base, I18n.t("admin.audience_segments_controller.use_membership_api"))
      end
      @audience_segment.errors.add(:name, :blank) if @audience_segment.name.blank?

      if @audience_segment.errors.empty? && @audience_segment.save
        process_initial_users if params[:user_identifiers].present? || params[:user_query_id].present?
        flash[:success] = flash[:success].presence || I18n.t("admin.audience_segments_controller.created")
        redirect_to admin_audience_segment_path(@audience_segment)
      else
        @active_user_queries = active_user_queries_options
        flash.now[:danger] = @audience_segment.errors_as_sentence
        render :new, status: :unprocessable_entity
      end
    end

    def update
      if @audience_segment.draft? && membership_inputs?
        @audience_segment.errors.add(:base, I18n.t("admin.audience_segments_controller.use_membership_api"))
        return render :edit, status: :unprocessable_entity
      end

      if audience_segment_params[:name].blank?
        @audience_segment.errors.add(:name, :blank)
        flash.now[:danger] = @audience_segment.errors_as_sentence
        return render :edit, status: :unprocessable_entity
      end

      if @audience_segment.with_edit_lock { @audience_segment.update(audience_segment_params) }
        flash[:success] = I18n.t("admin.audience_segments_controller.updated")
        redirect_to admin_audience_segment_path(@audience_segment)
      else
        flash.now[:danger] = @audience_segment.errors_as_sentence
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      if @audience_segment.with_edit_lock { @audience_segment.destroy }
        flash[:success] = I18n.t("admin.audience_segments_controller.deleted")
        redirect_to admin_audience_segments_path
      else
        flash[:danger] = @audience_segment.errors_as_sentence.presence ||
          I18n.t("admin.audience_segments_controller.cannot_delete_in_use")
        redirect_to admin_audience_segment_path(@audience_segment)
      end
    end

    def review; end

    def approve
      AudienceSegment.transaction do
        @audience_segment.approve!(review_token: params[:review_token])
        Audit::Logger.log(:internal, current_user, {
                            "action" => "audience_segment_approve",
                            "audience_segment_id" => @audience_segment.id
                          })
      end
      flash[:success] = I18n.t("admin.audience_segments_controller.approved")
      redirect_to admin_audience_segment_path(@audience_segment)
    end

    def add_users
      parse_result = SegmentedUsers::UserIdentifierParser.call(
        raw_input: params[:user_identifiers],
        user_query: params[:user_query_id],
      )

      if parse_result.query_error.present?
        flash[:danger] = parse_result.query_error
      elsif parse_result.valid_users.empty?
        flash[:danger] = I18n.t("admin.audience_segments_controller.no_valid_users_found")
      else
        existing_user_ids = @audience_segment.segmented_users
          .where(user_id: parse_result.valid_user_ids)
          .pluck(:user_id)
          .to_set
        users_to_add = parse_result.valid_user_ids.reject { |id| existing_user_ids.include?(id) }

        if users_to_add.any?
          SegmentedUsers::BulkUpsert.call(@audience_segment, user_ids: users_to_add)
        end

        messages = []
        if users_to_add.any?
          messages << I18n.t("admin.audience_segments_controller.users_added", count: users_to_add.size)
        end
        if existing_user_ids.any?
          messages << I18n.t("admin.audience_segments_controller.already_in_segment", count: existing_user_ids.size)
        end
        if parse_result.unresolved_identifiers.any?
          messages << I18n.t("admin.audience_segments_controller.could_not_resolve",
                             unresolved: parse_result.unresolved_identifiers.join(", "))
        end
        if parse_result.ineligible_users.any?
          messages << I18n.t("admin.audience_segments_controller.ineligible_users_warning",
                             count: parse_result.ineligible_users.size)
        end

        flash[:success] = messages.join(" ")
      end

      redirect_to admin_audience_segment_path(@audience_segment)
    end

    def remove_user
      user_id = params[:user_id]
      result = SegmentedUsers::BulkDelete.call(@audience_segment, user_ids: [user_id])
      if result&.succeeded&.any?
        flash[:success] = I18n.t("admin.audience_segments_controller.user_removed")
      else
        flash[:warning] = I18n.t("admin.audience_segments_controller.user_not_in_segment")
      end
      redirect_to admin_audience_segment_path(@audience_segment)
    end

    def remove_users
      user_ids = Array(params[:user_ids]).compact_blank
      if user_ids.present?
        result = SegmentedUsers::BulkDelete.call(@audience_segment, user_ids: user_ids)
        deleted_count = result&.succeeded&.size || 0
        if deleted_count.positive?
          flash[:success] = I18n.t("admin.audience_segments_controller.users_removed", count: deleted_count)
        else
          flash[:warning] = I18n.t("admin.audience_segments_controller.no_users_removed")
        end
      else
        flash[:warning] = I18n.t("admin.audience_segments_controller.no_users_selected")
      end
      redirect_to admin_audience_segment_path(@audience_segment)
    end

    private

    def set_audience_segment
      @audience_segment = AudienceSegment.find(params[:id])
    end

    def drafts_enabled?
      FeatureFlag.enabled?(:audience_segment_drafts)
    end

    def require_reviewable_draft
      head :not_found unless drafts_enabled? && @audience_segment.manual? && @audience_segment.draft?
    end

    def membership_inputs?
      %i[user_ids user_id user_identifiers user_query_id].any? do |key|
        params.key?(key) || params[:audience_segment]&.key?(key)
      end
    end

    def require_legacy_membership_editor
      return if @audience_segment.legacy?

      flash[:danger] = I18n.t("admin.audience_segments_controller.use_membership_api")
      redirect_to admin_audience_segment_path(@audience_segment)
    end

    def report_segment_error(exception)
      raise exception unless exception.record.is_a?(AudienceSegment)

      flash[:danger] = exception.record.errors_as_sentence
      redirect_to admin_audience_segment_path(@audience_segment)
    end

    def disallow_modifying_protected_segments
      if @audience_segment.approved?
        flash[:danger] = I18n.t("models.audience_segment.already_approved")
        return redirect_to admin_audience_segment_path(@audience_segment)
      end

      return if @audience_segment.manual?

      flash[:danger] = I18n.t("admin.audience_segments_controller.system_segment_protected")
      redirect_to admin_audience_segments_path
    end

    def audience_segment_params
      params.require(:audience_segment).permit(:name)
    end

    def active_user_queries_options
      return unless @audience_segment.legacy?

      UserQuery.active.select(:id, :name).order(:name)
    end

    def process_initial_users
      parse_result = SegmentedUsers::UserIdentifierParser.call(
        raw_input: params[:user_identifiers],
        user_query: params[:user_query_id],
      )

      if parse_result.valid_users.empty?
        flash[:warning] = I18n.t("admin.audience_segments_controller.no_valid_users_found")
        return
      end

      SegmentedUsers::BulkUpsert.call(@audience_segment, user_ids: parse_result.valid_user_ids)
      messages = [I18n.t("admin.audience_segments_controller.segment_created_with_users",
                         count: parse_result.valid_user_ids.size)]
      if parse_result.unresolved_identifiers.any?
        messages << I18n.t("admin.audience_segments_controller.could_not_resolve",
                           unresolved: parse_result.unresolved_identifiers.join(", "))
      end
      flash[:success] = messages.join(" ")
    end
  end
end
