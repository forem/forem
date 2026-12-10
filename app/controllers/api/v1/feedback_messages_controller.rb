module Api
  module V1
    class FeedbackMessagesController < ApiController
      before_action :authenticate_with_api_key!, only: :create
      before_action :authenticate!, :require_admin, only: :update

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
        feedback_message = FeedbackMessage.find(params[:id])
        result = feedback_message.update(feedback_message_params)
        render json: feedback_message, status: (result ? :ok : :unprocessable_entity)
      end

      private

      def feedback_message_params
        params.require(:feedback_message).permit(:status)
      end

      def require_admin
        authorize :reaction, :api?
      end
    end
  end
end
