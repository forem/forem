module Admin
  class FlagAppealsController < Admin::ApplicationController
    layout "admin"
    before_action :set_appeal, only: %i[show update]

    PER_PAGE = 25
    MAX_PAGE = 1000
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

    after_action only: %i[update] do
      Audit::Logger.log(:moderator, current_user, params.dup)
    end

    def index
      @status = params[:status].presence || "pending"
      relation = case @status
                 when "approved"
                   FlagAppeal.approved
                 when "rejected"
                   FlagAppeal.rejected
                 else
                   FlagAppeal.pending_review
                 end

      @flag_appeals = relation.recent_first.page(normalized_page).per(PER_PAGE).without_count.load
      preload_flag_appeal_associations(@flag_appeals)
    end

    def show; end

    def update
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
