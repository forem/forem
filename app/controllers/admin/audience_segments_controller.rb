module Admin
  class AudienceSegmentsController < Admin::ApplicationController
    DRAFT_BATCH_LIMIT = 100
    DRAFT_INPUT_BYTES = 8192

    layout "admin"

    MEMBERS_PER_PAGE = 25
    MAX_PAGE = 1000
    MEMBER_USER_COLUMNS = %i[id username name email profile_image base_email_eligible].freeze
    NON_ADMIN_MEMBER_USER_COLUMNS = %i[id username name profile_image base_email_eligible].freeze
    SEGMENT_COUNTS_CACHE_TTL = 5.minutes

    before_action :require_full_access, except: %i[index new create show edit update add_users remove_users]
    before_action :require_creation_access, only: %i[new create]
    before_action :check_draft_input, only: %i[create update add_users remove_users]
    before_action :forbid_user_query_for_non_admins, only: %i[create add_users]
    before_action :set_audience_segment, except: %i[index new create]
    around_action :with_draft_write_access, only: %i[update]
    before_action :require_reviewable_draft, only: %i[review approve]
    before_action :disallow_modifying_protected_segments,
                  only: %i[edit update destroy add_users remove_user remove_users]
    before_action :require_legacy_membership_editor, only: %i[add_users remove_user remove_users]
    rescue_from ActiveRecord::RecordInvalid, with: :report_segment_error
    helper_method :drafts_enabled?, :segment_access, :can_view_member_emails?, :can_access_emails?

    def index
      @audience_segments = segment_access.visible_segments.manual.order(created_at: :desc)

      if params[:search].present?
        @audience_segments = @audience_segments.where("name ILIKE ?", "%#{params[:search].strip}%")
      end

      @audience_segments = @audience_segments.page(params[:page] || 1).per(20)
      return render :own_drafts unless segment_access.full_access?

      @audience_segments = @audience_segments.including_user_counts
      segment_ids = @audience_segments.map(&:id)
      @email_counts = if can_access_emails? && segment_ids.any?
                        Email.where(audience_segment_id: segment_ids).group(:audience_segment_id).count
                      else
                        {}
                      end
      @system_segments = current_user.any_admin? ? AudienceSegment.system_segments_with_cached_counts : []
    end

    def show
      return render :draft_editor unless segment_access.full_access?
      return render :review unless @audience_segment.legacy?

      @segmented_users_scope = @audience_segment.segmented_users

      if params[:search].present?
        search_term = "%#{params[:search].strip.downcase}%"
        @segmented_users_scope = @segmented_users_scope.joins(:user).where(member_search_sql, term: search_term)
      end

      page = normalized_page
      @segmented_users = @segmented_users_scope
        .order("segmented_users.user_id DESC")
        .page(page)
        .per(MEMBERS_PER_PAGE)
        .without_count
        .load

      preload_member_users(@segmented_users)
      load_segment_summary_counts(page: page)
      @active_user_queries = active_user_queries_options
      @linked_emails = load_linked_emails
    end

    def new
      @audience_segment = build_segment
      return render :draft_editor unless segment_access.full_access?

      @active_user_queries = active_user_queries_options
    end

    def edit
      render :draft_editor unless segment_access.full_access?
    end

    def create
      @audience_segment = build_segment(audience_segment_params)
      return head :not_found if params[:create_draft].present? && !@audience_segment.draft?

      if @audience_segment.draft? && membership_inputs?
        @audience_segment.errors.add(:base, I18n.t("admin.audience_segments_controller.use_membership_api"))
      end
      @audience_segment.errors.add(:name, :blank) if @audience_segment.name.blank?

      if @audience_segment.errors.empty? && @audience_segment.save
        process_initial_users if params[:user_identifiers].present? ||
          (current_user.any_admin? && params[:user_query_id].present?)
        log_segment_write unless segment_access.full_access?
        flash[:success] = flash[:success].presence || I18n.t("admin.audience_segments_controller.created")
        redirect_to admin_audience_segment_path(@audience_segment)
      else
        render_invalid_form(:new)
      end
    end

    def update
      if @audience_segment.draft? && membership_inputs?
        @audience_segment.errors.add(:base, I18n.t("admin.audience_segments_controller.use_membership_api"))
        flash.now[:danger] = @audience_segment.errors_as_sentence
        return render :edit, status: :unprocessable_entity
      end

      if audience_segment_params[:name].blank?
        @audience_segment.errors.add(:name, :blank)
        return render_invalid_form(:edit)
      end

      if @audience_segment.with_edit_lock { @audience_segment.update(audience_segment_params) }
        log_segment_write unless segment_access.full_access?
        flash[:success] = I18n.t("admin.audience_segments_controller.updated")
        redirect_to admin_audience_segment_path(@audience_segment)
      else
        render_invalid_form(:edit)
      end
    end

    def destroy
      if @audience_segment.with_edit_lock { @audience_segment.destroy }
        expire_segment_counts_cache(@audience_segment)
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
      return update_draft_members(SegmentedUsers::BulkUpsert) unless segment_access.full_access?

      parse_result = SegmentedUsers::UserIdentifierParser.call(
        raw_input: params[:user_identifiers],
        user_query: (params[:user_query_id] if current_user.any_admin?),
        allow_email: can_view_member_emails?,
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
          expire_segment_counts_cache(@audience_segment)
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
        expire_segment_counts_cache(@audience_segment)
        flash[:success] = I18n.t("admin.audience_segments_controller.user_removed")
      else
        flash[:warning] = I18n.t("admin.audience_segments_controller.user_not_in_segment")
      end
      redirect_to admin_audience_segment_path(@audience_segment)
    end

    def remove_users
      return update_draft_members(SegmentedUsers::BulkDelete) unless segment_access.full_access?

      user_ids = Array(params[:user_ids]).compact_blank
      if user_ids.present?
        result = SegmentedUsers::BulkDelete.call(@audience_segment, user_ids: user_ids)
        deleted_count = result&.succeeded&.size || 0
        if deleted_count.positive?
          expire_segment_counts_cache(@audience_segment)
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

    def authorize_admin
      authorize AudienceSegment, :access?
      head :not_acceptable unless segment_access.full_access? || request.format.html?
    end

    def segment_access
      policy(AudienceSegment)
    end

    def can_view_member_emails?
      current_user.any_admin?
    end

    def can_access_emails?
      current_user.administrative_access_to?(resource: Email)
    end

    def forbid_user_query_for_non_admins
      return if current_user.any_admin?
      return unless params[:user_query_id].present? || params.dig(:audience_segment, :user_query_id).present?

      head :forbidden
    end

    def member_search_sql
      if can_view_member_emails?
        "LOWER(users.username) LIKE :term OR LOWER(users.name) LIKE :term OR LOWER(users.email) LIKE :term"
      else
        "LOWER(users.username) LIKE :term OR LOWER(users.name) LIKE :term"
      end
    end

    def load_linked_emails
      return [] unless can_access_emails?

      @audience_segment.emails
        .select(:id, :subject, :status, :type_of, :audience_segment_id)
        .order(id: :desc)
        .load
    end

    def require_full_access
      head :forbidden unless segment_access.full_access?
    end

    def require_creation_access
      head :forbidden unless segment_access.create?
    end

    def check_draft_input
      return if segment_access.full_access?

      if %w[create update].include?(action_name)
        head :forbidden if membership_inputs?
        return
      end

      return head :forbidden if %i[user_query_id user_ids user_id].any? { |key| params.key?(key) }

      input = params[:user_identifiers]
      return if input.is_a?(String) && input.bytesize <= DRAFT_INPUT_BYTES &&
        input.scan(/[^\s,;]+/).size.between?(1, DRAFT_BATCH_LIMIT)

      head :unprocessable_entity
    end

    def set_audience_segment
      @audience_segment = segment_access.visible_segments.find(params[:id])
    end

    def with_draft_write_access
      return yield if segment_access.full_access?

      @audience_segment.with_lock do
        if segment_access.edit_draft?(@audience_segment)
          yield
        else
          head :forbidden
        end
      end
    end

    def update_draft_members(service)
      parsed = SegmentedUsers::UserIdentifierParser.call(
        raw_input: params[:user_identifiers],
        allow_email: false,
        registered_only: true,
      )
      permitted = false
      @audience_segment.with_lock do
        permitted = segment_access.edit_draft?(@audience_segment)
        next unless permitted

        service.call(@audience_segment, user_ids: parsed.valid_user_ids) if parsed.valid_user_ids.any?
        log_segment_write
      end
      return head :forbidden unless permitted

      flash[:success] = I18n.t("admin.audience_segments_controller.membership_processed")
      redirect_to admin_audience_segment_path(@audience_segment)
    end

    def log_segment_write
      Audit::Logger.log(:internal, current_user, {
                          "action" => "audience_segment_#{action_name}", "audience_segment_id" => @audience_segment.id
                        })
    end

    def render_invalid_form(template)
      flash.now[:danger] = @audience_segment.errors_as_sentence
      return render :draft_editor, status: :unprocessable_entity unless segment_access.full_access?

      @active_user_queries = active_user_queries_options if template == :new
      render template, status: :unprocessable_entity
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
      return unless segment_access.full_access?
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

    def build_segment(attributes = {})
      segment = AudienceSegment.new(attributes.merge(type_of: :manual))
      segment.review_state = :draft if drafts_enabled? || !segment_access.full_access?
      segment.draft_author = current_user unless segment_access.full_access?
      segment
    end

    def normalized_page
      raw_page = params[:page]
      parsed_page = raw_page.is_a?(String) || raw_page.is_a?(Integer) ? raw_page.to_i : 1
      parsed_page.clamp(1, MAX_PAGE)
    end

    def active_user_queries_options
      return unless current_user.any_admin? && @audience_segment.legacy?

      UserQuery.active.select(:id, :name).order(:name).load
    end

    def preload_member_users(segmented_users)
      return if segmented_users.empty?

      columns = can_view_member_emails? ? MEMBER_USER_COLUMNS : NON_ADMIN_MEMBER_USER_COLUMNS
      ActiveRecord::Associations::Preloader.new(
        records: segmented_users,
        associations: :user,
        scope: User.select(*columns),
      ).call
    end

    def load_segment_summary_counts(page:)
      if params[:search].blank? && page == 1 && @segmented_users.empty?
        @total_members_count = 0
        @email_eligible_count = 0
        @audience_segment.user_count = 0
        return
      end

      counts = Rails.cache.fetch(segment_counts_cache_key(@audience_segment), expires_in: SEGMENT_COUNTS_CACHE_TTL) do
        total = compute_segment_total_count(page: page)
        email_eligible = @audience_segment.manual? && total.zero? ? 0 : @audience_segment.email_eligible_users.count
        { total: total, email_eligible: email_eligible }
      end

      @total_members_count = counts[:total]
      @email_eligible_count = counts[:email_eligible]
      @audience_segment.user_count = @total_members_count
    end

    def compute_segment_total_count(page:)
      return @segmented_users.size if params[:search].blank? && page == 1 && @segmented_users.size < MEMBERS_PER_PAGE
      return @audience_segment.segmented_users.count if @audience_segment.manual?

      AudienceSegment.cached_system_user_counts[@audience_segment.id].to_i
    end

    def segment_counts_cache_key(segment)
      "admin/#{segment.cache_key_with_version}/summary_counts"
    end

    def expire_segment_counts_cache(segment)
      Rails.cache.delete(segment_counts_cache_key(segment))
    end

    def process_initial_users
      parse_result = SegmentedUsers::UserIdentifierParser.call(
        raw_input: params[:user_identifiers],
        user_query: (params[:user_query_id] if current_user.any_admin?),
        allow_email: can_view_member_emails?,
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
