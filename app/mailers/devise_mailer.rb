class DeviseMailer < Devise::Mailer
  include Rails.application.routes.url_helpers
  self.mailer_name = 'devise/mailer'

  default reply_to: proc { ForemInstance.reply_to_email_address }

  include Deliverable

  before_action :use_settings_general_values
  before_action :setup_subforem_context

  # Prevent Ahoy from adding click tracking to security emails (causes spam filtering)
  def save_ahoy_options; end

  # Security emails must not get link tracking (see save_ahoy_options no-op /
  # spam-filter risk); the same applies on the Customer.io route.
  before_action { customerio_delivery_options(tracked: false) }

  def use_settings_general_values
    Devise.mailer_sender =
      "#{Settings::Community.community_name} <#{ForemInstance.from_email_address}>"
    ActionMailer::Base.default_url_options[:host] = Settings::General.app_domain
  end

  # Existing custom methods
  # rubocop:disable Style/OptionHash
  def invitation_instructions(record, token, opts = {})
    @message = opts[:custom_invite_message]
    @footnote = opts[:custom_invite_footnote]
    headers = { subject: opts[:custom_invite_subject].presence || "Invitation Instructions" }

    customerio_delivery_options(
      transactional_message_id: "dev_invitation_instructions",
      message_data: {
        "invite_url" => accept_user_invitation_url(invitation_token: token),
        "custom_message" => @message.presence,
        "custom_footnote" => @footnote.presence,
        "community_name" => Settings::Community.community_name
      },
    )

    super(record, token, opts.merge(headers))
  end
  # rubocop:enable Style/OptionHash

  def confirmation_instructions(record, token, opts = {})
    @name = record.name
    @resource = record

    # Re-setup subforem context now that we have the user
    setup_subforem_context

    # Get the community name for this subforem
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    # Customize the sender and subject
    Devise.mailer_sender = "#{community_name} <#{ForemInstance.from_email_address}>"
    opts[:subject] = "#{@name}, confirm your #{community_name} account"

    customerio_delivery_options(
      transactional_message_id: "dev_confirmation_instructions",
      # The body carries a live confirmation link, so keep it out of delivery history.
      disable_message_retention: true,
      message_data: {
        "confirmation_url" => user_confirmation_url(confirmation_token: token, host: @subforem_domain),
        "name" => @name,
        "community_name" => community_name
      },
    )

    super
  end

  def reset_password_instructions(record, token, opts = {})
    @admin_triggered_by = opts[:admin_triggered_by]
    # Intentionally does NOT set @resource/re-run setup_subforem_context here
    # (unlike confirmation_instructions/invitation_instructions): pre-PR, this
    # action had no override, so @subforem_id/@subforem_domain and the global
    # ActionMailer::Base.default_url_options[:host] are whatever the
    # class-level before_action :setup_subforem_context already resolved
    # (the DEFAULT subforem, since no user is known at that point). Mutating
    # them here would change the SMTP-mode link host on multi-subforem
    # instances, which must stay byte-for-byte identical to before this PR.
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_reset_password_instructions",
      # The body carries a live reset link, so keep it out of delivery history.
      disable_message_retention: true,
      message_data: {
        "reset_url" => edit_user_password_url(reset_password_token: token),
        "name" => record.name,
        "community_name" => community_name,
        "admin_triggered_by" => @admin_triggered_by
      },
    )

    super
  end

  def unlock_instructions(record, token, opts = {})
    # See the comment in reset_password_instructions above: no @resource /
    # setup_subforem_context re-invocation here, to keep SMTP-mode link host
    # resolution (default subforem) identical to pre-PR behavior.
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_unlock_instructions",
      # The body carries a live unlock link, so keep it out of delivery history.
      disable_message_retention: true,
      message_data: {
        "unlock_url" => user_unlock_url(unlock_token: token),
        "name" => record.name,
        "community_name" => community_name
      },
    )

    super
  end

  private

  # Override find_user_for_email to work with Devise's @resource
  def find_user_for_email
    @resource || @user || (params&.[](:user))
  end

  # Determine subforem ID from user
  def determine_subforem_id(user)
    default_id = Subforem.cached_default_id
    return default_id if default_id.nil? || Subforem.disabled_by_env?

    if user.respond_to?(:onboarding_subforem_id)
      user.onboarding_subforem_id || default_id
    else
      default_id
    end
  rescue ActiveRecord::StatementInvalid
    # Table might exist but have schema issues
    nil
  end

  # Determine subforem domain from subforem ID
  def determine_subforem_domain(subforem_id)
    domain = if subforem_id
               Subforem.cached_id_to_domain_hash[subforem_id] || Subforem.cached_default_domain
             else
               Subforem.cached_default_domain
             end
    
    # Fall back to Settings::General.app_domain if no subforem domain is available
    domain ||= Settings::General.app_domain rescue nil
    
    # Ultimate fallback to ApplicationConfig if Settings table doesn't exist
    domain ||= ApplicationConfig["APP_DOMAIN"]
    
    # Add port for development
    if Rails.env.development? && domain && !domain.include?(":#{URL.dev_port}")
      domain = "#{domain}:#{URL.dev_port}"
    end
    
    domain
  rescue ActiveRecord::StatementInvalid
    # If there's a database error, fall back to ApplicationConfig
    ApplicationConfig["APP_DOMAIN"]
  end

  # Setup subforem context for the email
  def setup_subforem_context
    user = find_user_for_email
    @subforem_id = determine_subforem_id(user)
    @subforem_domain = determine_subforem_domain(@subforem_id)
    
    # Set the host for URL generation if we have a domain
    ActionMailer::Base.default_url_options[:host] = @subforem_domain if @subforem_domain.present?
  rescue ActiveRecord::StatementInvalid, ActiveRecord::NoDatabaseError => e
    # Handle cases where database/tables don't exist yet (e.g., during initial setup)
    Rails.logger.warn("DeviseMailer: Could not setup subforem context: #{e.message}")
    @subforem_id = nil
    @subforem_domain = Settings::General.app_domain rescue ApplicationConfig["APP_DOMAIN"]
    ActionMailer::Base.default_url_options[:host] = @subforem_domain if @subforem_domain.present?
  end
end
