module Admin
  class FlagAppealsController < Admin::ApplicationController
    layout "admin"
    before_action :authorize_read, only: %i[index show]
    before_action :authorize_update_action, only: :update
    before_action :set_appeal, only: :show

    PER_PAGE = 25
    MAX_PAGE = 1000
    STATUS_FILTERS = %w[pending approved rejected].freeze
    RECOMMENDATION_FILTERS = %w[all human_review auto_unflag confirm_flag].freeze
    USER_COLUMNS = %i[id name username score].freeze
    RESOLVED_BY_COLUMNS = %i[id name].freeze
    APPEALABLE_SCOPES = {
      "Article" => -> { Article.select(:id, :title, :path, :score, :body_markdown) },
      "Comment" => -> { Comment.select(:id, :user_id, :commentable_id, :commentable_type, :score, :body_markdown) },
      "User" => -> { User.select(:id, :name, :username) }
    }.freeze
    COMMENTABLE_SCOPES = {
      "Article" => -> { Article.select(:id, :title, :path) },
      "PodcastEpisode" => -> { PodcastEpisode.select(:id, :title, :slug, :podcast_id).includes(:podcast) }
    }.freeze

    after_action only: %i[update], if: :unrestricted_flag_appeal_admin? do
      Audit::Logger.log(:moderator, current_user, params.dup)
    end

    def index
      @status = normalized_status(params[:status])
      @ai_recommendation = normalized_recommendation(params[:ai_recommendation])
      relation = case @status
                 when "approved"
                   FlagAppeal.approved
                 when "rejected"
                   FlagAppeal.rejected
                 else
                   FlagAppeal.pending_review
                 end
      relation = relation.where(ai_recommendation: @ai_recommendation) unless @ai_recommendation == "all"

      @flag_appeals = relation.recent_first.page(normalized_page).per(PER_PAGE).without_count.load
      preload_flag_appeal_associations(@flag_appeals)
    end

    def show; end

    def update
      return update_restricted unless unrestricted_flag_appeal_admin?

      set_appeal
      return already_resolved_redirect if @appeal.approved? || @appeal.rejected?

      case params[:resolution]
      when "approve"
        return already_resolved_redirect unless Appeals::Resolver.approve(appeal: @appeal, admin: current_user)

        flash[:notice] = I18n.t("admin.flag_appeals_controller.approved")
      when "reject"
        return already_resolved_redirect unless Appeals::Resolver.reject(appeal: @appeal, admin: current_user)

        flash[:notice] = I18n.t("admin.flag_appeals_controller.rejected")
      else
        flash[:alert] = I18n.t("admin.flag_appeals_controller.invalid_action")
      end

      redirect_to admin_flag_appeals_path(status: redirect_status)
    end

    private

    def unrestricted_flag_appeal_admin?
      return @unrestricted_flag_appeal_admin if defined?(@unrestricted_flag_appeal_admin)

      @unrestricted_flag_appeal_admin = FlagAppealPolicy.new(current_user, :flag_appeal).unrestricted?
    end

    def authorize_read
      authorize :flag_appeal, :"#{action_name}?"
    end

    def authorize_update_action
      case params[:resolution]
      when "approve"
        authorize :flag_appeal, :approve?
      when "reject"
        authorize :flag_appeal, :reject?
      else
        policy = FlagAppealPolicy.new(current_user, :flag_appeal)
        raise Pundit::NotAuthorizedError unless policy.approve? || policy.reject?
      end
    end

    def update_restricted
      resolution = params[:resolution].is_a?(String) ? params[:resolution] : ""
      unless FlagAppeals::Resolve::VALID_RESOLUTIONS.include?(resolution)
        flash[:alert] = I18n.t("admin.flag_appeals_controller.invalid_action")
        return redirect_to root_path
      end

      result = FlagAppeals::Resolve.call(
        actor: current_user,
        id: params[:id],
        resolution: resolution,
        audit_channel: :moderator,
        enforce_rate_limit: true,
      )

      case result.status
      when :ok
        if result.changed?
          flash[:notice] = I18n.t("admin.flag_appeals_controller.#{resolution == 'approve' ? 'approved' : 'rejected'}")
        else
          flash[:alert] = I18n.t("admin.flag_appeals_controller.already_resolved")
        end
      when :conflict
        flash[:alert] = I18n.t("admin.flag_appeals_controller.already_resolved")
      else
        flash[:alert] = I18n.t("admin.flag_appeals_controller.restricted_refused")
      end

      redirect_to root_path
    end

    def already_resolved_redirect
      flash[:alert] = I18n.t("admin.flag_appeals_controller.already_resolved")
      redirect_to admin_flag_appeals_path(status: redirect_status)
    end

    def redirect_status
      @appeal.pending_review? ? "pending" : @appeal.status
    end

    def set_appeal
      @appeal = FlagAppeal.find(params[:id])
    end

    def normalized_status(value)
      STATUS_FILTERS.include?(value) ? value : "pending"
    end

    def normalized_recommendation(value)
      RECOMMENDATION_FILTERS.include?(value) ? value : "all"
    end

    def normalized_page
      raw = params[:page]
      page = raw.is_a?(String) || raw.is_a?(Integer) ? raw.to_i : 1
      page.clamp(1, MAX_PAGE)
    end

    # Batch-preloads appealing users (+ roles), resolving admins (only when present),
    # polymorphic appealables with trimmed columns, and comment authors/commentables
    # so rendering the queue never fires per-row N+1 queries or hydrates large HTML/vector blobs.
    def preload_flag_appeal_associations(appeals)
      records = appeals.to_a
      return if records.empty?

      ActiveRecord::Associations::Preloader.new(
        records: records,
        associations: :user,
        scope: User.select(*USER_COLUMNS),
      ).call

      users = records.filter_map(&:user)
      ActiveRecord::Associations::Preloader.new(records: users, associations: :roles).call if users.any?

      resolved_appeals = records.select { |appeal| appeal.resolved_by_id.present? }
      if resolved_appeals.any?
        ActiveRecord::Associations::Preloader.new(
          records: resolved_appeals,
          associations: :resolved_by,
          scope: User.select(*RESOLVED_BY_COLUMNS),
        ).call
      end

      records.group_by(&:appealable_type).each do |type, typed_appeals|
        next if type.blank?

        scope = APPEALABLE_SCOPES[type]&.call
        ActiveRecord::Associations::Preloader.new(records: typed_appeals, associations: :appealable, scope: scope).call
      end

      preload_comment_appealable_associations(records)
    end

    def preload_comment_appealable_associations(records)
      comments = records.filter_map { |appeal| appeal.appealable if appeal.appealable_type == "Comment" }
      return if comments.empty?

      ActiveRecord::Associations::Preloader.new(
        records: comments,
        associations: :user,
        scope: User.select(:id, :username),
      ).call

      comments.group_by(&:commentable_type).each do |type, typed_comments|
        next if type.blank?

        scope = COMMENTABLE_SCOPES[type]&.call
        ActiveRecord::Associations::Preloader.new(
          records: typed_comments,
          associations: :commentable,
          scope: scope,
        ).call
      end
    end
  end
end
