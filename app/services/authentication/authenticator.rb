module Authentication
  # TODO: [@forem/oss] use strategy pattern for the three cases
  #   described below.
  #   Make the decision early which one of the 3 cases we're dealing with
  #   and then call either NewUserStrategy, UpdateUserStrategy or
  #   LoggedInUserStrategy. I think the resulting three classes would be much
  #   easier to understand and they can still share methods by inheriting
  #   from a basic AuthStrategy.

  # Authenticator will perform one of these tree operations:
  # 1. create a new user and match it to its authentication identity
  # 2. update an existing user and align it to its authentication identity
  # 3. return the current user if a user is given (already logged in scenario)
  class Authenticator
    MAX_RETRIES = 1
    SYNTHETIC_USERNAME_FIELDS = %i[
      apple_username
      facebook_username
      google_oauth2_username
    ].freeze
    private_constant :SYNTHETIC_USERNAME_FIELDS

    # @api public
    #
    # @see #initialize method for parameters
    #
    # @return [User] when the given provider is valid
    #
    # @raise [Authentication::Errors::PreviouslySuspended] when the user was already suspended
    # @raise [Authentication::Errors::SpammyEmailDomain] when the associated email is spammy
    def self.call(...)
      new(...).call
    end

    # auth_payload is the payload schema, see https://github.com/omniauth/omniauth/wiki/Auth-Hash-Schema
    def initialize(auth_payload, current_user: nil, cta_variant: nil, expected_user: nil)
      @provider = load_authentication_provider(auth_payload)

      @current_user = current_user
      @expected_user = expected_user
      @cta_variant = cta_variant
    end

    # @api private
    def call
      with_uniqueness_retry { authenticate! }
    rescue StandardError => e
      # Notify DataDog if something goes wrong in the transaction,
      # and then ensure that we re-raise and bubble up the error.
      ForemStatsClient.increment("identity.errors", tags: ["error:#{e.class}", "message:#{e.message}"])
      raise e
    end

    private

    def authenticate!
      identity = Identity.build_from_omniauth(provider)
      guard_against_spam_from!(identity: identity)

      if (linked_identity = current_user_identity)
        refresh_identity(identity, linked_identity)
        return current_user
      end
      guard_account_switch!(identity) if current_user

      # These variables need to be set outside of the scope of the
      # transaction in order to be used after the transaction is completed.
      log_to_datadog = false
      new_mlh_identity = false
      id_provider, authed_user = nil

      ActiveRecord::Base.transaction(requires_new: true) do
        user = proper_user(identity)
        verify_expected_user!(user)

        first_user = Settings::General.waiting_on_first_user
        user = if user.nil?
                 find_or_create_user!
               else
                 update_user(user)
               end
        user.set_initial_roles!(first_user: first_user)

        identity.user = user if identity.user_id.blank?
        new_identity = identity.new_record?
        successful_save = identity.save!

        log_to_datadog = new_identity && successful_save
        id_provider = identity.provider

        # A newly linked mlh identity puts the MLH Core user id (its uid) into
        # User#trackable_payload, so surface a user_updated to the DEV → Core
        # sync — which keys off profile_updated_at.
        new_mlh_identity = new_identity && identity.provider == "mlh"
        user.profile_updated_at = Time.current if new_mlh_identity

        user.save!
        flag_spam_user(user) if account_less_than_a_week_old?(user, identity)
        authed_user = user
      end

      Users::PrefillMlhProfileWorker.perform_async(authed_user.id) if new_mlh_identity

      if log_to_datadog
        # Notify DataDog if a new identity was successfully created.
        ForemStatsClient.increment("identity.created", tags: ["provider:#{id_provider}"])
      end

      # Return the successfully-authed used from the transaction.
      authed_user
    end

    def guard_against_spam_from!(identity:)
      domain = identity.email.split("@")[-1]
      return unless domain
      return if Settings::Authentication.acceptable_domain?(domain: domain)

      message = I18n.t("services.authentication.authenticator.not_allowed")

      raise Authentication::Errors::SpammyEmailDomain, message
    end

    attr_reader :provider, :current_user, :cta_variant

    # Loads the proper authentication provider from the available ones
    def load_authentication_provider(auth_payload)
      provider_class = Authentication::Providers.get!(auth_payload.provider)
      provider_class.new(auth_payload)
    end

    def current_user_identity
      current_user&.identities&.find_by(provider: provider.name)
    end

    # A completed re-auth always refreshes the linked row's token and stored
    # auth payload with the just-received data. This matters most for an
    # identity created through the admin API rather than a completed OAuth
    # flow, which starts with no token and no payload at all.
    #
    # `incoming_identity` is built by `Identity.build_from_omniauth`, so it is
    # only persisted when the payload's provider + uid already exist in the
    # database. That gives three cases:
    #
    #   1. the payload is the row the user is already linked through: refresh
    #      it in place.
    #   2. the payload's uid is unclaimed and the linked row has no stored auth
    #      payload: that link was machine-created, and completing OAuth as the
    #      new uid proves the user owns it, so move the link onto it.
    #   3. anything else: no-op. A uid held by some other identity is never
    #      taken over, and a link the user established themselves is never
    #      silently moved.
    def refresh_identity(incoming_identity, linked_identity)
      if incoming_identity.persisted?
        return unless incoming_identity.id == linked_identity.id

        incoming_identity.save!
      elsif linked_identity.auth_data_dump.nil?
        repoint_identity(incoming_identity, linked_identity)
      end
    end

    # Moves a payload-less link onto the uid the user just authenticated as.
    # Touching the user afterwards is what surfaces the new uid to the outbound
    # sync, the same profile_updated_at signal a freshly linked identity sends.
    def repoint_identity(incoming_identity, linked_identity)
      ActiveRecord::Base.transaction do
        linked_identity.update!(
          uid: incoming_identity.uid,
          token: incoming_identity.token,
          secret: incoming_identity.secret,
          auth_data_dump: incoming_identity.auth_data_dump,
        )

        current_user.profile_updated_at = Time.current
        current_user.save!
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
      # A concurrent request can claim the same provider + uid first. Leave the
      # existing link as it was rather than failing the whole callback.
      ForemStatsClient.increment(
        "identity.errors",
        tags: ["error:#{e.class}", "provider:#{linked_identity.provider}"],
      )
      nil
    end

    def guard_account_switch!(identity)
      candidate = identity.user || verified_email_user
      return if candidate.nil? || candidate == current_user

      raise ::Authentication::Errors::Ineligible if candidate.spam_or_suspended?

      raise ::Authentication::Errors::AccountSwitchConfirmation, candidate
    end

    def verified_email_user
      email = normalized_user_email
      return if email.blank?

      user = User.find_by(email: email)
      user&.confirmed? ? user : nil
    end

    def verify_expected_user!(user)
      return unless @expected_user
      return if user == @expected_user && user.confirmed? && !user.spam_or_suspended?

      raise ::Authentication::Errors::Ineligible
    end

    def proper_user(identity)
      if current_user
        Rails.logger.debug { "Current user exists: #{current_user.id}" }
        current_user
      elsif identity.user
        Rails.logger.debug { "Identity user found: #{identity.user.id}" }
        identity.user
      elsif normalized_user_email.present?
        user = User.find_by(email: normalized_user_email)
        Rails.logger.debug { "User found by email: #{user&.id}" }
        user
      end
    end

    def normalized_user_email
      provider.user_email.to_s.strip.downcase.presence
    end

    def with_uniqueness_retry
      retries = 0
      begin
        yield
      rescue ActiveRecord::RecordNotUnique
        raise unless retries < MAX_RETRIES

        retries += 1
        retry
      rescue ActiveRecord::RecordInvalid => e
        raise unless retries < MAX_RETRIES && uniqueness_error?(e)

        retries += 1
        retry
      end
    end

    def uniqueness_error?(error)
      taken_message = I18n.t("validators.cross_model_slug_validator.is_taken")
      error.record&.errors&.details&.values&.flatten&.any? do |detail|
        detail[:error] == :taken || detail[:error] == taken_message
      end
    end

    def find_or_create_user!
      username = provider.user_nickname
      suspended_user = Users::SuspendedUsername.previously_suspended?(username)
      raise ::Authentication::Errors::PreviouslySuspended if suspended_user

      User.new.tap do |user|
        user.assign_attributes(normalize_user_data(provider.new_user_data))
        ensure_profile_image(user)
        resolve_colliding_provider_username(user)
        user.assign_attributes(default_user_fields)
        user.onboarding_subforem_id = RequestStore.store[:subforem_id] if RequestStore.store[:subforem_id].present?

        user.set_remember_fields
        user.skip_confirmation!

        # The user must be saved in the database before
        # we assign the user to a new identity.
        user.new_record? ? user.save! : user.save # Throw excption if new record.
      end
    end

    def normalize_user_data(data)
      normalized = data.dup
      if normalized[:remote_profile_image_url].is_a?(File)
        normalized[:profile_image] = normalized.delete(:remote_profile_image_url)
      end
      normalized
    end

    def ensure_profile_image(user)
      return if user.profile_image.present? || user.remote_profile_image_url.present?

      user.profile_image = Images::ProfileImageGenerator.call
    end

    # Resolve collisions on provider username columns so signup and subsequent
    # sign-ins succeed without hitting unique indexes or overwriting another
    # account's handle. Synthetic columns (Apple/Facebook/Google) truncate and
    # are disambiguated with a numeric suffix; external handles preserve their
    # previous value or stay unset until available.
    def resolve_colliding_provider_username(user)
      field = provider.user_username_field
      return if user.persisted? && !user.will_save_change_to_attribute?(field)

      provider_username = user.public_send(field).presence
      return unless provider_username && provider_username_taken?(user, field, provider_username)

      replacement = colliding_provider_username_replacement(user, field, provider_username)
      user.public_send(:"#{field}=", replacement)
    end

    def colliding_provider_username_replacement(user, field, provider_username)
      previous_username = user.persisted? ? user.attribute_in_database(field) : nil
      return previous_username if previous_username.present?
      return available_provider_username(field, provider_username) if SYNTHETIC_USERNAME_FIELDS.include?(field)

      nil
    end

    def provider_username_taken?(user, field, provider_username)
      scope = user.persisted? ? User.where.not(id: user.id) : User.all
      scope.exists?(field => provider_username)
    end

    def available_provider_username(field, base_username)
      suffix = 1
      loop do
        suffix_str = "_#{suffix}"
        candidate = "#{base_username[0...(25 - suffix_str.length)]}#{suffix_str}"
        return candidate unless User.exists?(field => candidate)

        suffix += 1
      end
    end

    def default_user_fields
      password = Devise.friendly_token(20)
      {
        password: password,
        password_confirmation: password,
        signup_cta_variant: cta_variant,
        registered: true,
        registered_at: Time.current
      }
    end

    def update_user(user)
      reclaiming = reclaim_unconfirmed_user?(user)
      if reclaiming
        user.lock!
        reclaiming = reclaim_unconfirmed_user?(user)
      end

      if user.spam_or_suspended?
        reset_unconfirmed_credentials!(user) if reclaiming
        return user
      end

      user.tap do |model|
        model.unlock_access! if model.access_locked?

        if model.confirmed?
          # We don't want to update users' email or any other fields if they're
          # connecting an existing account that already has a confirmed email.
          model.assign_attributes(provider.existing_user_data.except(:email))
        else
          # If the user doesn't have a confirmed email we can update their email
          # and trust it because the auth provider confirmed email ownership
          model.assign_attributes(provider.existing_user_data)
        end

        if reclaiming
          reset_unconfirmed_credentials!(model)
          confirm_reclaimed_user!(model)
        end

        resolve_colliding_provider_username(model)
        ensure_profile_image(model)
        update_profile_updated_at(model)

        model.set_remember_fields
      end
    end

    # When a signed-out OAuth login proves ownership of an email belonging to an
    # existing unconfirmed account, treat it as an ownership transfer rather than
    # a profile update so pre-registered passwords and tokens cannot survive.
    def reclaim_unconfirmed_user?(user)
      current_user.nil? && !user.confirmed? && matching_provider_email?(user)
    end

    def matching_provider_email?(user)
      normalized_user_email.present? &&
        user.email.present? &&
        user.email.strip.downcase == normalized_user_email
    end

    def reset_unconfirmed_credentials!(user)
      password = Devise.friendly_token(32)
      user.assign_attributes(
        password: password,
        password_confirmation: password,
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
    end

    def confirm_reclaimed_user!(user)
      user.skip_confirmation!
      user.skip_reconfirmation!
      return unless user.invited_to_sign_up?

      user.accept_invitation
      user.registered = true
      user.registered_at ||= Time.current
      user.name = provider.payload.info.name.to_s.strip[0, 100].presence || user.username if user.name.blank?
    end

    def update_profile_updated_at(user)
      field_name = "#{provider.user_username_field}_changed?"
      user.profile_updated_at = Time.current if user.public_send(field_name)
    end

    def account_less_than_a_week_old?(_user, logged_in_identity)
      user_identity_age = extract_created_at_from_payload(logged_in_identity)

      # last one is a fallback in case both are nil
      range = 1.week.ago.beginning_of_day..Time.current
      range.cover?(user_identity_age)
    end

    def extract_created_at_from_payload(logged_in_identity)
      # Safely extract raw_info, handling cases where auth_data_dump, extra, or raw_info may be nil
      # This can happen with some OAuth providers like MLH that may not provide raw_info
      auth_data = logged_in_identity.auth_data_dump
      return Time.current if auth_data.nil? || auth_data.extra.nil?

      raw_info = auth_data.extra.raw_info
      return Time.current if raw_info.nil?

      if raw_info.created_at.present?
        Time.zone.parse(raw_info.created_at)
      elsif raw_info.auth_time.present?
        Time.zone.at(raw_info.auth_time)
      else
        Time.current
      end
    end

    def flag_spam_user(user)
      Slack::Messengers::PotentialSpammer.call(user: user)
    end
  end
end
