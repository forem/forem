module Api
  module V1
    class FeedbackMessagesController < ApiController
      before_action :authenticate_with_api_key!, only: :create
      before_action :authenticate!, only: :update
      before_action :set_no_cache_header, only: %i[create update]

      def create
        authorize :spam_report, :create?
        report = SpamReports::Submit.call(reporter: @user, reported_url: params.require(:reported_url),
                                          reason: params.require(:reason), evidence_url: params[:evidence_url])
        if report.previously_new_record?
          Audit::Logger.log(:admin_api, @user,
                            { "action" => "api_spam_report_create", "feedback_message_id" => report.id })
        end
        render json: { id: report.id }, status: report.previously_new_record? ? :created : :ok
      end

      def update
        authorize :feedback_message, :resolve?
        result = FeedbackMessages::Resolve.call(
          actor: @user,
          id: params[:id],
          status: feedback_message_params[:status],
          audit_channel: :admin_api,
          enforce_rate_limit: true,
        )

        if result.status == :ok
          payload = if result.restricted?
                      { id: result.feedback_message.id, status: result.feedback_message.status }
                    else
                      result.feedback_message
                    end
          render json: payload, status: :ok
        elsif result.restricted?
          error_unprocessable_entity(result.error)
        else
          render json: result.feedback_message, status: :unprocessable_entity
        end
      end

      private

      def feedback_message_params
        params.require(:feedback_message).permit(:status)
      end

      def set_no_cache_header
        response.headers["Cache-Control"] = "no-store"
        response.headers["Surrogate-Control"] = "no-store"
      end
    end
  end
end
