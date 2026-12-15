class OrganizationLeadFormsController < ApplicationController
  include OrganizationAdminScoped
  before_action :set_no_cache_header, only: %i[index edit]
  before_action :set_lead_form, only: %i[edit update destroy toggle submissions]
  before_action :check_lead_forms_feature

  def index
    load_lead_forms
  end

  def edit
    load_lead_forms
    render :index
  end

  def create
    @lead_form = @organization.lead_forms.build(lead_form_params)
    if @lead_form.save
      flash[:settings_notice] = I18n.t("views.organization_settings.lead_forms.created")
      redirect_to organization_lead_forms_path(@organization.slug)
    else
      load_lead_forms
      render :index
    end
  end

  def update
    if @lead_form.update(lead_form_params)
      flash[:settings_notice] = I18n.t("views.organization_settings.lead_forms.updated")
      redirect_to organization_lead_forms_path(@organization.slug)
    else
      load_lead_forms
      render :index
    end
  end

  def destroy
    @lead_form.destroy
    flash[:settings_notice] = I18n.t("views.organization_settings.lead_forms.deleted")
    redirect_to organization_lead_forms_path(@organization.slug)
  end

  def toggle
    @lead_form.update!(active: !@lead_form.active?)
    flash[:settings_notice] = if @lead_form.active?
                                I18n.t("views.organization_settings.lead_forms.activated")
                              else
                                I18n.t("views.organization_settings.lead_forms.deactivated")
                              end
    redirect_to organization_lead_forms_path(@organization.slug)
  end

  def submissions
    respond_to do |format|
      format.csv do
        @submissions = @lead_form.lead_submissions.includes(:user).order(created_at: :desc)
        response.headers["Content-Type"] = "text/csv"
        response.headers["Content-Disposition"] = "attachment; filename=#{@lead_form.title.parameterize}-leads.csv"
        render template: "organization_lead_forms/submissions"
      end
    end
  end

  private

  def load_lead_forms
    @lead_forms = @organization.lead_forms.order(created_at: :desc)
    @submission_counts = LeadSubmission.where(organization_lead_form_id: @lead_forms.map(&:id))
      .group(:organization_lead_form_id).count
  end

  def check_lead_forms_feature
    not_found unless FeatureFlag.enabled?(:org_lead_forms, FeatureFlag::Actor[@organization])
  end

  def set_lead_form
    @lead_form = @organization.lead_forms.find(params[:id])
  end

  def lead_form_params
    params.require(:organization_lead_form).permit(:title, :description, :button_text)
  end
end
