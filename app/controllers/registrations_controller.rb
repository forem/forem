class RegistrationsController < Devise::RegistrationsController
  prepend_before_action :require_no_authentication, only: []

  DISALLOWED_REDIRECT_PATHS = %w[
    /users/password
    /users/sign_in
    /enter
    /signout_confirm
    /magic_links
  ].freeze

  def new
    @safe_redirect_uri = safe_redirect_uri_param

    if user_signed_in?
      return redirect_to(@safe_redirect_uri.presence || root_path(signin: "true"))
    end

    if @safe_redirect_uri.present?
      store_location_for(:user, @safe_redirect_uri)
    else
      store_referer_location_if_safe
    end

    if !Subforem.disabled_by_env? &&
        RequestStore.store[:subforem_id] &&
        RequestStore.store[:root_subforem_id] &&
        RequestStore.store[:subforem_id] != RequestStore.store[:default_subforem_id] &&
        RequestStore.store[:subforem_id] != RequestStore.store[:root_subforem_id]
      subforem = Subforem.find_by(id: RequestStore.store[:root_subforem_id])
      return unless subforem

      query_params = { state: params[:state].is_a?(String) ? params[:state] : "" }
      query_params[:redirect_uri] = @safe_redirect_uri if @safe_redirect_uri.present?
      enter_path = "/enter?#{query_params.to_query}"
      return redirect_to URL.url(enter_path, subforem), allow_other_host: true, status: :moved_permanently
    end

    super
  end

  def create
    authorize(params, policy_class: RegistrationPolicy)

    unless recaptcha_verified?
      error = Captcha.provider.error_key
      flash[:notice] = I18n.t("registrations_controller.error.#{error}")
      return redirect_to new_user_registration_path(state: "email_signup")
    end

    first_user = Settings::General.waiting_on_first_user
    # Save the user and claim its initial roles in one transaction, as the
    # OAuth path does, so a failed first-user claim (e.g. mascot creation)
    # also rolls back the user and the signup can be retried.
    User.transaction do
      build_devise_resource
      resource.set_initial_roles!(first_user: first_user) if resource.persisted?
    end

    if resource.persisted?
      if resource.creator?
        prepare_new_forem_instance
        sign_in(resource)
        redirect_to new_admin_creator_setting_path
      elsif ForemInstance.smtp_enabled?
        session[ConfirmationsController::PENDING_CONFIRMATION_SESSION_KEY] = resource.id
        redirect_to confirm_email_path(email: resource.email)
      else
        sign_in(resource)
        redirect_to root_path
      end
    else
      render action: "by_email"
    end
  end

  private

  # Users::ClaimFirstUser has already set waiting_on_first_user to false and
  # created the mascot account.
  def prepare_new_forem_instance
    Discover::RegisterWorker.perform_async # Register Forem instance on https://discover.forem.com
  end

  def recaptcha_verified?
    return true unless Captcha::CheckRegistrationEnabled.call

    Captcha.provider.verify(context: self, action: "signup")
  end

  def check_allowed_email(resource)
    domain = resource.email.split("@").last
    return true if Settings::Authentication.acceptable_domain?(domain: domain)

    resource.email = nil
    # Alright, this error message isn't quite correct.  Is the email
    # from a blocked domain?  Or an explicitly allowed domain.  I
    # think this is enough.
    resource.errors.add(:email, I18n.t("registrations_controller.error.domain"))
  end

  def build_devise_resource
    build_resource(sign_up_params)
    resource.registered_at = Time.current
    resource.build_setting(editor_version: "v2")
    resource.profile_image = Images::ProfileImageGenerator.call if resource.profile_image.blank?
    if Settings::General.waiting_on_first_user
      resource.password_confirmation = resource.password
    end
    check_allowed_email(resource) if resource.email.present?
    resource.onboarding_subforem_id = RequestStore.store[:subforem_id] if RequestStore.store[:subforem_id].present?
    # A savepoint, so a unique violation does not abort the enclosing transaction.
    User.transaction(requires_new: true) { resource.save } if resource.email.present?
  rescue ActiveRecord::RecordNotUnique
    User.uncached { resource.validate }
    resource.errors.add(:email, :taken) if resource.errors.empty?
    false
  end

  def safe_redirect_uri_param
    raw = params[:redirect_uri]
    return unless raw.is_a?(String) && raw.start_with?("/")
    return if raw.start_with?("//") || raw.include?("\\")

    uri = URI.parse(raw)
    return if uri.scheme.present? || uri.host.present? || uri.path.blank?
    return unless uri.path.start_with?("/") && !uri.path.start_with?("//")
    return if disallowed_redirect_path?(uri.path)

    uri.to_s
  rescue URI::InvalidURIError
    nil
  end

  def store_referer_location_if_safe
    return if request.referer.blank?

    referer_uri = URI.parse(request.referer)
    return unless referer_uri.host == URI.parse(request.base_url).host
    return if referer_uri.path.blank?
    return if disallowed_redirect_path?(referer_uri.path)

    store_location_for(:user, request.referer)
  rescue URI::InvalidURIError
    nil
  end

  def disallowed_redirect_path?(path)
    normalized = path.downcase
    DISALLOWED_REDIRECT_PATHS.any? { |disallowed| normalized == disallowed || normalized.start_with?("#{disallowed}/") }
  end
end
