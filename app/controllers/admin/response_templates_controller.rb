module Admin
  class ResponseTemplatesController < Admin::ApplicationController
    layout "admin"

    PER_PAGE = 50
    INDEX_COLUMNS = %i[id title type_of user_id].freeze

    after_action only: %i[create update destroy] do
      Audit::Logger.log(:moderator, current_user, params.dup)
    end

    def index
      relation = if params[:filter].present?
                   ResponseTemplate.where(type_of: params[:filter])
                 else
                   ResponseTemplate.all
                 end

      @response_templates = relation
        .select(*INDEX_COLUMNS)
        .order(id: :desc)
        .page(params[:page])
        .per(PER_PAGE)
        .without_count
      preload_users(@response_templates)
    end

    def new
      @response_template = ResponseTemplate.new
    end

    def edit
      @response_template = ResponseTemplate.find(params[:id])
    end

    def create
      @response_template = ResponseTemplate.new(permitted_params)
      @response_template.user = find_user_via_identifier params[:response_template][:user_identifier]
      if @response_template.save
        flash[:success] =
          I18n.t("admin.response_templates_controller.saved",
                 title: @response_template.title)
        redirect_to admin_response_templates_path
      else
        flash[:danger] = @response_template.errors_as_sentence
        render :new
      end
    end

    def update
      @response_template = ResponseTemplate.find(params[:id])
      @response_template.user = find_user_via_identifier params[:response_template][:user_identifier]

      if @response_template.update(permitted_attributes(ResponseTemplate))
        flash[:success] =
          I18n.t("admin.response_templates_controller.updated",
                 title: @response_template.title)
        redirect_to edit_admin_response_template_path(@response_template)
      else
        flash[:danger] = @response_template.errors_as_sentence
        render :edit
      end
    end

    def destroy
      @response_template = ResponseTemplate.find(params[:id])

      if @response_template.destroy
        flash[:success] =
          I18n.t("admin.response_templates_controller.deleted",
                 title: @response_template.title)
      else
        flash[:danger] = @response_template.errors_as_sentence # this will probably never fail
      end

      redirect_back(fallback_location: admin_response_templates_path)
    end

    private

    def preload_users(templates)
      records = templates.to_a
      return if records.empty?

      ActiveRecord::Associations::Preloader.new(
        records: records,
        associations: :user,
        scope: User.select(:id, :username),
      ).call
    end

    def find_user_via_identifier(identifier)
      return if identifier.blank?

      UsersQuery.find identifier
    end

    def permitted_params
      params.require(:response_template).permit(:body_markdown, :user_id, :content, :title, :type_of, :content_type)
    end
  end
end
