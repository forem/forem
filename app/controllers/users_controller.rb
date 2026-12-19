class UsersController < ApplicationController
  before_action :set_no_cache_header
  before_action :authenticate_user!, only: %i[leave_org add_org_admin remove_org_admin remove_from_org]
  before_action :check_suspended, only: %i[update update_password cancel_email_change]
  before_action :set_user,
                only: %i[update update_password request_destroy full_delete remove_identity]
  after_action :verify_authorized,
               except: %i[index signout_confirm add_org_admin remove_org_admin remove_from_org confirm_destroy]

  def index
    @users = sidebar_suggestions || User.none
  end

  # Unlike other methods in this controller, this does _NOT_ assume the current_user is *the* user
  def show
    skip_authorization
    user = User.find(params[:id])
    # authorize user, :show?

    respond_to do |format|
      format.json do
        render json: user.as_json(attributes_for_show)
      end
    end
  rescue ActiveRecord::RecordNotFound
    error_not_found
  end

  # GET /settings/@tab
  def edit
    unless current_user
      skip_authorization
      return redirect_to sign_up_path
    end
    set_user
    set_current_tab(params["tab"] || "profile")
    handle_settings_tab
  end

  # PATCH/PUT /users/:id.:format
  def update
    set_current_tab(params["user"]["tab"])
    set_users_setting_and_notification_setting

    if @user.update(permitted_attributes(@user))
      # NOTE: [@rhymes] this queues a job to fetch the feed each time the profile is updated, regardless if the user
      # explicitly requested "Feed fetch now" or simply updated any other field
      import_articles_from_feed(@user)

      notice = I18n.t("users_controller.updated_profile")
      if @user.export_requested?
        notice += I18n.t("users_controller.send_export")
        include_images = ActiveModel::Type::Boolean.new.cast(params.dig(:user, :export_include_images)) || false
        if include_images
          ExportContentWorker.perform_async(@user.id, @user.email, true)
        else
          ExportContentWorker.perform_async(@user.id, @user.email)
        end
      end
      if @user.setting.experience_level.present?
        cookies.permanent[:user_experience_level] = @user.setting.experience_level.to_s
      end
      flash[:settings_notice] = notice
      @user.touch(:profile_updated_at)
      respond_to do |format|
        format.json { render json: { success: true, user: @user } }
        format.html { redirect_to "/settings/#{@tab}" }
      end
    else
      error_message = @user.errors.full_messages.join(", ")

      respond_to do |format|
        format.json { render json: { success: false, error: error_message }, status: :bad_request }
        format.html do
          if @tab
            render :edit, status: :bad_request
          else
            flash[:error] = error_message
            redirect_to "/settings"
          end
        end
      end
    end
  end

  def request_destroy
    set_current_tab("account")

    if destroy_request_in_progress?
      notice = I18n.t("users_controller.deletion_in_progress")
      flash[:settings_notice] = notice
      redirect_to user_settings_path(@tab)
    elsif @user.email?
      Users::RequestDestroy.call(@user)
      notice = I18n.t("users_controller.deletion_requested")
      flash[:settings_notice] = notice
      redirect_to user_settings_path(@tab)
    else
      flash[:settings_notice] = I18n.t("users_controller.provide_email")
      redirect_to user_settings_path("account")
    end
  end

  def confirm_destroy
    @user = current_user

    if @user
      authorize @user
    else
      flash[:alert] = I18n.t("users_controller.log_in_to_delete")
      redirect_to sign_up_path and return
    end

    destroy_token = Rails.cache.read("user-destroy-token-#{@user.id}", local_cache: false)

    if destroy_token.blank?
      flash[:settings_notice] = I18n.t("users_controller.token_expired")
      redirect_to user_settings_path("account")
    elsif destroy_token != params[:token]
      Honeycomb.add_field("destroy_token", destroy_token)
      Honeycomb.add_field("token", params[:token])

      raise ActionController::RoutingError, "Not Found"
    end
  end

  def full_delete
    set_current_tab("account")
    if @user.email?
      Users::DeleteWorker.perform_async(@user.id)
      Authentication::AuthToken.revoke_for_user!(@user.id)
      sign_out @user
      flash[:global_notice] = I18n.t("users_controller.deletion_scheduled")
      redirect_to new_user_registration_path
    else
      flash[:settings_notice] = I18n.t("users_controller.provide_email_delete")
      redirect_to user_settings_path("account")
    end
  end

  def remove_identity
    set_current_tab("account")

    error_message = I18n.t("errors.messages.try_again_email", email: ForemInstance.contact_email)
    unless Authentication::Providers.enabled?(params[:provider])
      flash[:error] = error_message
      redirect_to user_settings_path(@tab)
      return
    end

    provider = Authentication::Providers.get!(params[:provider])

    identity = @user.identities.find_by(provider: provider.provider_name)

    if identity && @user.identities.size > 1
      identity.destroy

      @user.update(
        provider.user_username_field => nil,
        :profile_updated_at => Time.current,
      )

      # GitHub repositories are tied with the existence of the GitHub identity
      # as we use the user's GitHub token to fetch them from the API.
      # We should delete them when a user unlinks their GitHub account.
      @user.github_repos.destroy_all if provider.provider_name == :github

      flash[:settings_notice] =
        I18n.t("users_controller.removed_identity", provider: provider.official_name)
    else
      flash[:error] = error_message
    end

    redirect_to user_settings_path(@tab)
  end

  def join_org
    authorize User
    secret = params[:org_secret].is_a?(String) ? params[:org_secret].strip : nil
    if secret.present? && (@organization = Organization.find_by(secret: secret))
      OrganizationMembership.create(user_id: current_user.id, organization_id: @organization.id, type_of_user: "member")
      flash[:settings_notice] =
        I18n.t("users_controller.joined_org", organization_name: @organization.name)
    else
      flash[:error] = I18n.t("users_controller.invalid_secret")
    end
    redirect_to "/settings/organization"
  end

  def leave_org
    org = Organization.find_by(id: params[:organization_id])
    not_found unless org
    authorize org
    OrganizationMembership.find_by(organization_id: org.id, user_id: current_user.id)&.destroy
    flash[:settings_notice] = I18n.t("users_controller.left_org")
    redirect_to "/settings/organization"
  end

  def add_org_admin
    org = Organization.find_by(id: params[:organization_id])
    not_authorized unless org && current_user&.org_admin?(org)

    adminable = User.find(params[:user_id])
    membership = OrganizationMembership.active.find_by(user_id: adminable.id, organization_id: org.id)

    not_authorized unless membership

    membership.update(type_of_user: "admin")
    flash[:settings_notice] = I18n.t("users_controller.added_admin", name: adminable.name)
    redirect_to organization_settings_path(org.slug)
  end

  def remove_org_admin
    org = Organization.find_by(id: params[:organization_id])
    not_authorized unless org && current_user&.org_admin?(org)

    unadminable = User.find(params[:user_id])
    not_authorized unless unadminable.org_admin?(org)

    OrganizationMembership.find_by(user_id: unadminable.id, organization_id: org.id).update(type_of_user: "member")
    flash[:settings_notice] = I18n.t("users_controller.removed_admin", name: unadminable.name)
    redirect_to organization_settings_path(org.slug)
  end

  def remove_from_org
    org = Organization.find_by(id: params[:organization_id])
    not_authorized unless org && current_user&.org_admin?(org)

    removable = User.find(params[:user_id])
    removable_org_membership = OrganizationMembership.find_by(user_id: removable.id, organization_id: org.id)

    not_authorized unless removable_org_membership

    # destroy (not delete) so a withdrawn invitation's notification is cleaned up too
    removable_org_membership.destroy
    flash[:settings_notice] = I18n.t("users_controller.removed_member", name: removable.name)
    redirect_to organization_settings_path(org.slug)
  end

  def signout_confirm; end

  def cancel_email_change
    unless current_user
      skip_authorization
      redirect_to sign_up_path
      return
    end

    set_user
    set_current_tab("profile")
    cancelled_email = @user.cancel_pending_email_change!
    if cancelled_email
      Note.create(
        noteable: @user,
        reason: "email_change_cancelled",
        content: "User cancelled pending email change to #{cancelled_email}",
      )
      flash[:settings_notice] = t("users_controller.email_change_cancelled")
    else
      flash[:settings_notice] = t("users_controller.no_pending_email_change")
    end
    redirect_to user_settings_path(@tab)
  end

  def handle_settings_tab
    case @tab
    when "customization"
      @users_setting = @user.setting
    when "notifications"
      @users_notification_setting = @user.notification_setting
    when "organization"
      handle_organization_tab
    when "billing"
      handle_billing_tab
    when "response-templates"
      handle_response_templates_tab
    when "extensions"
      @github_repositories_show = @user.authenticated_through?(:github)
      handle_response_templates_tab
    else
      not_found unless @tab.in?(Constants::Settings::TAB_LIST.map { |t| t.downcase.tr(" ", "-") })
    end
  end

  def update_password
    set_current_tab("account")

    if @user.update_with_password(password_params)
      bypass_sign_in(@user)
      remember_me(@user) if cookies[:remember_user_token].present?
      flash[:settings_notice] = I18n.t("devise.passwords.updated_not_active")
      redirect_to user_settings_path(@tab)
    else
      Honeycomb.add_field("error", @user.errors.messages.compact_blank)
      Honeycomb.add_field("errored", true)

      if @tab
        render :edit, status: :bad_request
      else
        flash[:error] = @user.errors_as_sentence
        redirect_to user_settings_path
      end
    end
  end

  def toggle_spam
    if request.put?
      authorize(:user_moderation, :mark_spam?)
    else
      authorize(current_user || User)
    end

    @target_user = User.find_by(id: params[:id])
    error_not_found and return unless @target_user

    begin
      case request.method_symbol
      when :put
        result = Users::MarkAsSpam.call(
          actor: @current_user,
          target_user: @target_user,
          note: "Mark as Spam from user profile",
          audit_channel: :moderator,
          audit_payload: {
            "action" => "add_spam_role_to_user",
            "controller" => params[:controller],
            "target_user_id" => @target_user.id
          },
          enforce_rate_limit: :delegated,
        )
        if result.status == :unprocessable_entity
          render json: { error: result.error, status: 422 }, status: :unprocessable_entity
          return
        end
      when :delete
        manager = Moderator::ManageActivityAndRoles.new(admin: @current_user, user: @target_user, user_params: {})
        manager.handle_user_status("Good standing", "Set in good standing from user profile")
        Audit::Logger.log(:moderator, @current_user, {
                            "action" => "remove_spam_role_from_user",
                            "controller" => params[:controller],
                            "target_user_id" => @target_user.id
                          })
      else
        render json, status: :method_not_allowed
      end
      head :no_content
    rescue Pundit::NotAuthorizedError, RateLimitChecker::LimitReached
      raise
    rescue StandardError => e
      Rails.logger.error("Failed to toggle spam status for user #{params[:id]}: #{e.message}")
      respond_to do |format|
        format.html { redirect_to "/dashboard", notice: I18n.t("articles_controller.deleted") }
        format.json { head :internal_server_error }
      end
    end
  end

  private

  def handle_organization_tab
    @organizations = @current_user.member_organizations.order(name: :asc)
    @organization = Organization.new
  end

  def handle_billing_tab
    stripe_code = current_user.stripe_id_code
    return if stripe_code.blank? || stripe_code == "special"

    initialize_stripe
    @customer = Payments::Customer.get(stripe_code)
  end

  def handle_response_templates_tab
    @personal_response_templates = current_user.response_templates
    templates = policy_scope(ResponseTemplate)
    @trusted_response_templates = templates.where(type_of: "mod_comment")
    selected = templates.find_by(id: params[:id]) if params[:id].present?
    @response_template = selected || ResponseTemplate.new
  end

  def set_user
    @user = current_user
    not_found unless @user
    authorize @user
  end

  def set_users_setting_and_notification_setting
    return unless @user

    @users_setting = @user.setting
    @users_notification_setting = @user.notification_setting
  end

  def set_current_tab(current_tab = "profile")
    @tab = current_tab
  end

  def destroy_request_in_progress?
    Rails.cache.exist?("user-destroy-token-#{@user.id}", local_cache: false)
  end

  def import_articles_from_feed(user)
    return if user.setting.feed_url.blank?

    Feeds::ImportArticlesWorker.perform_async(user.id)
  end

  def password_params
    params.permit(:current_password, :password, :password_confirmation)
  end

  def sidebar_suggestions
    return if params[:state].to_s != "sidebar_suggestions"

    Users::SuggestForSidebar.call(current_user, params[:tag]).sample(3)
  end

  def error_not_found
    render json: { error: "not found", status: 404 }, status: :not_found
  end

  def attributes_for_show
    default_options = { only: %i[id username] }

    methods = []
    methods << :suspended if current_user&.trusted? || current_user&.any_admin?
    methods << :spam if current_user&.any_admin?

    options_to_merge = methods.empty? ? {} : { methods: methods }

    default_options.merge(options_to_merge)
  end
end
