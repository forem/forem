module Admin
  class GDPRDeleteRequestsController < Admin::ApplicationController
    layout "admin"

    INDEX_COLUMNS = %i[id name username email created_at].freeze
    PER_PAGE = 50

    def index
      @gdpr_delete_requests = Admin::GDPRDeleteRequestsQuery
        .call(search: params[:search])
        .select(*INDEX_COLUMNS)
        .page(params[:page])
        .per(PER_PAGE)
        .load

      return if params[:search].present?

      @gdpr_delete_requests.instance_variable_set(:@total_count, ::GDPRDeleteRequest.cached_count)
    end

    def destroy
      @gdpr_delete_request = ::GDPRDeleteRequest.find(params[:id])

      begin
        ::GDPRDeleteRequest.transaction(requires_new: true) do
          @gdpr_delete_request.destroy!

          AuditLog.create!(
            user: current_user,
            category: "admin.gdpr_delete.confirm",
            roles: current_user.roles_name,
            slug: "gdpr_delete_confirm",
            data: {
              user_id: @gdpr_delete_request.user_id
            },
          )
        end
        flash[:success] = I18n.t("admin.gdpr_delete_requests_controller.deleted")
      rescue StandardError => e
        flash[:danger] = e.message
      end

      redirect_to admin_gdpr_delete_requests_path
    end
  end
end
