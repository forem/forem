module Api
  module V1
    class FlagAppealsController < ApiController
      before_action :authenticate!
      before_action :set_no_cache_header

      def update
        resolution = resolution_param
        authorize_resolution!(resolution)

        unless FlagAppeals::Resolve::VALID_RESOLUTIONS.include?(resolution)
          return error_unprocessable_entity("Invalid resolution")
        end

        result = FlagAppeals::Resolve.call(
          actor: @user,
          id: params[:id],
          resolution: resolution,
          audit_channel: :admin_api,
          enforce_rate_limit: true,
        )

        case result.status
        when :ok
          render json: {
            id: result.appeal.id,
            status: result.appeal.status,
            appealable_type: result.appeal.appealable_type
          }, status: :ok
        when :conflict
          render json: { error: result.error, status: 409 }, status: :conflict
        else
          error_unprocessable_entity(result.error)
        end
      end

      private

      def resolution_param
        raw = params[:resolution]
        raw.is_a?(String) ? raw : ""
      end

      def authorize_resolution!(resolution)
        case resolution
        when "approve"
          authorize :flag_appeal, :approve?
        when "reject"
          authorize :flag_appeal, :reject?
        else
          policy = FlagAppealPolicy.new(@user, :flag_appeal)
          raise Pundit::NotAuthorizedError unless policy.approve? || policy.reject?
        end
      end

      def set_no_cache_header
        response.headers["Cache-Control"] = "no-store"
        response.headers["Surrogate-Control"] = "no-store"
      end
    end
  end
end
