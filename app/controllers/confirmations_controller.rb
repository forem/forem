class ConfirmationsController < Devise::ConfirmationsController
  PENDING_CONFIRMATION_SESSION_KEY = :pending_confirmation_user_id

  # GET /resource/confirmation?confirmation_token=abcdef
  def show
    confirmation_token = params[:confirmation_token]
    pending_user = initial_confirmation_user(confirmation_token)
    initial_confirmation = pending_user.present? && pending_user.confirmed_at.blank?
    trusted_browser = initial_confirmation && session[PENDING_CONFIRMATION_SESSION_KEY] == pending_user.id

    password_setup_token = nil
    if initial_confirmation && !trusted_browser
      confirmed_resource, password_setup_token =
        confirm_and_reclaim_initial_user(confirmation_token, pending_user)
      self.resource = confirmed_resource
    else
      self.resource = resource_class.confirm_by_token(confirmation_token)
    end
    yield resource if block_given?

    if resource.errors.empty?
      session.delete(PENDING_CONFIRMATION_SESSION_KEY) if initial_confirmation

      set_flash_message!(:notice, :confirmed)
      sign_in(resource)

      if password_setup_token.present?
        flash[:global_notice] = I18n.t("confirmations_controller.set_password")
        redirect_to edit_user_password_path(reset_password_token: password_setup_token)
      elsif resource.creator?
        redirect_to new_admin_creator_setting_path
      else
        respond_with_navigational(resource) { redirect_to after_confirmation_path_for(resource_name, resource) }
      end
    else
      respond_with_navigational(resource.errors, status: :unprocessable_entity) { render :new }
    end
  end

  def create
    self.resource = resource_class.send_confirmation_instructions(resource_params)
    resource.errors.clear # Don't leak user information, like paranoid mode.

    message = I18n.t("confirmations_controller.email_sent", email: ForemInstance.contact_email)
    flash.now[:global_notice] = message
    render :new
  end

  private

  def initial_confirmation_user(confirmation_token)
    return if confirmation_token.blank?

    # Match Devise's raw-token-first lookup, with support for legacy digested tokens.
    user = resource_class.find_by(confirmation_token: confirmation_token)
    return user if user.present?

    digest = Devise.token_generator.digest(resource_class, :confirmation_token, confirmation_token)
    resource_class.find_by(confirmation_token: digest)
  end

  # Lock the row while confirming and rotating so a concurrent request cannot
  # observe or overwrite credentials from the untrusted confirmation.
  def confirm_and_reclaim_initial_user(confirmation_token, pending_user)
    setup_token = nil
    resource = nil

    pending_user.with_lock do
      next if pending_user.confirmed_at.present?

      resource = resource_class.confirm_by_token(confirmation_token)
      setup_token = reclaim_pre_registered_credentials!(resource) if resource.errors.empty?
    end

    resource ||= resource_class.confirm_by_token(confirmation_token)
    [resource, setup_token]
  end

  # Email confirmation proves ownership of the inbox, not ownership of the
  # password saved before confirmation. If the link is not opened in the browser
  # that registered the account, replace any pre-registered credentials and ask
  # the confirming user to choose a new password.
  def reclaim_pre_registered_credentials!(user)
    user.update_columns(
      encrypted_password: Devise::Encryptor.digest(User, Devise.friendly_token(32)),
      confirmation_token: nil,
      confirmation_sent_at: nil,
      unconfirmed_email: nil,
      reset_password_token: nil,
      reset_password_sent_at: nil,
      sign_in_token: nil,
      sign_in_token_sent_at: nil,
      unlock_token: nil,
      remember_token: nil,
      remember_created_at: nil,
    )
    revoked = Authentication::AuthToken.revoke_for_user!(user.id)
    raise "Unable to revoke existing authentication tokens" unless revoked

    user.send(:set_reset_password_token)
  end
end
