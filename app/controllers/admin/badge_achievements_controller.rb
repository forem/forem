module Admin
  class BadgeAchievementsController < Admin::ApplicationController
    layout "admin"
    before_action :authorize_index, only: :index
    before_action :authorize_award, only: %i[award award_badges]
    before_action :authorize_revoke, only: :destroy

    # Lists badge achievements ordered by reverse primary key with trimmed columns and countless pagination.
    def index
      @q = BadgeAchievement
        .select(:id, :user_id, :badge_id, :created_at)
        .includes(:badge, :user)
        .order(id: :desc)
        .ransack(params[:q])
      @badge_achievements = @q.result.page(params[:page] || 1).per(15).without_count
    end

    def destroy
      @badge_achievement = BadgeAchievement.find(params[:id])

      if @badge_achievement.destroy
        Audit::Logger.log(
          :moderator,
          current_user,
          {
            "action" => "admin_badge_achievement_destroy",
            "badge_achievement_id" => @badge_achievement.id,
            "badge_id" => @badge_achievement.badge_id,
            "user_id" => @badge_achievement.user_id,
            "target_user_id" => @badge_achievement.user_id
          },
        )
        render json: { message: I18n.t("admin.badge_achievements_controller.deleted") }, status: :ok
      else
        render json: { error: "Something went wrong." }, status: :unprocessable_entity
      end
    end

    def award
      @all_badges = Badge.select(:title, :slug).order(title: :asc)
    end

    def award_badges
      if permitted_params[:badge].blank?
        raise ArgumentError,
              I18n.t("admin.badge_achievements_controller.award")
      end

      usernames = permitted_params[:usernames].downcase.split(/\s*,\s*/)
      consume_restricted_award_limit!(usernames)
      include_default_description = permitted_params[:include_default_description] == "1"
      message = permitted_params[:message_markdown].presence ||
        I18n.t("admin.badge_achievements_controller.congrats", community: ::Settings::Community.community_name)
      BadgeAchievements::BadgeAwardWorker
        .perform_async(usernames,
                       permitted_params[:badge],
                       message,
                       include_default_description)

      Audit::Logger.log(
        :moderator,
        current_user,
        {
          "action" => "admin_badge_achievement_award_queued",
          "badge_slug" => permitted_params[:badge],
          "recipient_count" => usernames.compact_blank.size
        },
      )

      flash[:success] = I18n.t("admin.badge_achievements_controller.rewarded")
      redirect_to award_redirect_path
    rescue ArgumentError => e
      flash[:danger] = e.message
      redirect_to award_redirect_path
    end

    private

    def authorize_index
      authorize :badge_achievement, :index?
    end

    def authorize_award
      authorize :badge_achievement, :award?
    end

    def authorize_revoke
      authorize :badge_achievement, :revoke?
    end

    def consume_restricted_award_limit!(usernames)
      return if BadgeAchievementPolicy.new(current_user, :badge_achievement).unrestricted?

      usernames.compact_blank.each do
        current_user.rate_limiter.consume!(:api_badge_achievement_creation)
      end
    end

    def award_redirect_path
      if BadgeAchievementPolicy.new(current_user, :badge_achievement).index?
        admin_badge_achievements_path
      else
        admin_badge_achievements_award_badges_path
      end
    end

    def permitted_params
      params.permit(:usernames, :badge, :message_markdown, :include_default_description)
    end
  end
end
