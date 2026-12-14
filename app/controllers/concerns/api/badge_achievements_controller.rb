module Api
  module BadgeAchievementsController
    extend ActiveSupport::Concern

    ACTION_POLICY_MAP = {
      "index" => :index?,
      "show" => :show?,
      "create" => :award?,
      "destroy" => :revoke?
    }.freeze

    included do
      before_action :set_no_cache_header
    end

    def index
      achievements = BadgeAchievement.order(created_at: :desc).page(params[:page]).per(50)
      render json: achievements
    end

    def show
      achievement = BadgeAchievement.find(params[:id])
      render json: achievement
    end

    def create
      achievement = BadgeAchievement.new(badge_achievement_params)

      @user.with_lock do
        raise Pundit::NotAuthorizedError unless BadgeAchievementPolicy.new(@user, :badge_achievement).award?

        unless achievement.valid?
          render_invalid_achievement(achievement)
          next
        end

        @user.rate_limiter.consume!(:api_badge_achievement_creation)

        if achievement.save
          payload = {
            "action" => "api_badge_achievement_create", "badge_achievement_id" => achievement.id,
            "badge_id" => achievement.badge_id, "user_id" => achievement.user_id,
            "target_user_id" => achievement.user_id
          }
          Audit::Logger.log(:admin_api, @user, payload)
          render json: achievement, status: :created
        else
          render_invalid_achievement(achievement)
        end
      end
    end

    def destroy
      achievement = BadgeAchievement.find(params[:id])
      destroyed = achievement.with_lock do
        @user.reload
        raise Pundit::NotAuthorizedError unless BadgeAchievementPolicy.new(@user, :badge_achievement).revoke?

        achievement.destroy
        achievement.destroyed?
      end
      if destroyed
        payload = {
          "action" => "api_badge_achievement_destroy", "badge_achievement_id" => achievement.id,
          "badge_id" => achievement.badge_id, "user_id" => achievement.user_id,
          "target_user_id" => achievement.user_id
        }
        Audit::Logger.log(:admin_api, @user, payload)
      end
      head :no_content
    end

    private

    def badge_achievement_params
      params.require(:badge_achievement).permit(
        :user_id,
        :badge_id,
        :rewarding_context_message_markdown,
        :include_default_description,
        metadata: {},
      )
    end

    def render_invalid_achievement(achievement)
      if (existing = existing_achievement_for(achievement))
        render json: { errors: achievement.errors.full_messages, achievement_id: existing.id }, status: :conflict
      else
        render json: { errors: achievement.errors.full_messages }, status: :unprocessable_entity
      end
    end

    def existing_achievement_for(achievement)
      return unless achievement.errors.of_kind?(:badge_id, :taken)

      BadgeAchievement.find_by(user_id: achievement.user_id, badge_id: achievement.badge_id)
    end

    def require_admin
      authorize :badge_achievement, ACTION_POLICY_MAP.fetch(action_name, :api?)
    end

    def set_no_cache_header
      response.headers["Cache-Control"] = "no-store"
      response.headers["Surrogate-Control"] = "no-store"
    end
  end
end
