module Deliverable
  extend ActiveSupport::Concern

  CUSTOMERIO_FLAG = :customerio_email_delivery

  # Temporary rollout switch, expected to be removed at full cutover.
  #
  # While CUSTOMERIO_FLAG is only partially on, the guards that skip broadcast
  # email for the enabled cohort (CustomMailer, Emails::BatchCustomSendWorker)
  # assume Customer.io is already sending that broadcast from a campaign of its
  # own. Until it is, those recipients get nothing at all. Enabling this flag
  # keeps Forem authoring the broadcast and lets it go out over the Customer.io
  # body-passthrough path instead, so the cohort is never silently skipped.
  #
  # Turn it off once Customer.io owns the campaign, and delete it -- along with
  # the two guards it gates -- at full cutover, when customerio_email_cutover?
  # stops every Forem-side broadcast anyway.
  CUSTOMERIO_BROADCAST_PASSTHROUGH_FLAG = :customerio_broadcast_passthrough

  # Backoff is 2^n seconds capped at 5 minutes, so 20 holds span ~1 hour.
  CUSTOMERIO_LINK_HOLD_ATTEMPTS = 20

  # Devise mail a confirmed person is actively waiting on: an email-change
  # confirmation, a password reset, an unlock. Dropping one leaves them unable
  # to get back into or update their account, so it is never dropped for want
  # of an mlh identity (see hold_for_link?).
  SECURITY_ACTIONS = %w[confirmation_instructions reset_password_instructions unlock_instructions].freeze
  # 2^1..2^7 seconds, ~4 minutes in total. 97% of links land within 2 minutes.
  SECURITY_LINK_HOLD_ATTEMPTS = 7

  # A user's Customer.io id. Callers that mail someone after destroying their
  # user capture it first and pass it on as params[:customerio_id].
  def self.customerio_id_for(user)
    user.identities.where(provider: "mlh").pick(:uid)
  end

  included do
    before_action :set_perform_deliveries
    after_action  :set_delivery_options
  end

  # Kept so hold_until_linked can replay the exact mailer call.
  def process(method_name, *args)
    @customerio_action_args = args
    super
  end

  # Mailer actions call this before mail() to attach the Customer.io
  # transactional template id and its Liquid payload, e.g.
  #   customerio_delivery_options(transactional_message_id: "dev_new_reply_email",
  #                               message_data: { "comment" => ... })
  # A mailer that belongs to an event-triggered campaign rather than a
  # transactional message names the event instead, e.g.
  #   customerio_delivery_options(customerio_event_name: "digest_ready",
  #                               message_data: { "articles" => [...] })
  # Name the event bare: DeliveryMethods::CustomerIoEvent splices in the
  # deploy's APP_NAME before sending it.
  # Ignored unless the message routes through Customer.io.
  def customerio_delivery_options(options)
    @customerio_delivery_options = (@customerio_delivery_options || {}).merge(options)
  end

  def set_perform_deliveries
    self.perform_deliveries = ForemInstance.smtp_enabled?
  end

  def set_delivery_options
    # A mailer action may decline to send by returning before mail() -- Rails
    # then swaps in a NullMail. Every branch below touches mail(), which with
    # @_mail_was_called still false would render the message the action
    # deliberately skipped, and blow up on its unset ivars.
    return unless @_mail_was_called

    if deliver_via_customerio?
      return hold_until_linked if hold_for_link?

      customerio_recipient&.request_customerio_profile if customerio_mlh_uid

      # Deliverable on a Customer.io-only instance (no SMTP creds) must still
      # send, so the per-message flag overrides the SMTP-based default above.
      message.perform_deliveries = true
      options = @customerio_delivery_options || {}
      options = options.merge(
        # identifiers are always controller-resolved and intentionally override
        # anything passed via customerio_delivery_options.
        identifiers: customerio_identifiers,
        # layout data is a floor, not a ceiling: a mailer may override any of
        # it by passing the same key through customerio_delivery_options.
        message_data: layout_message_data.merge(options[:message_data] || {}),
      )

      # Both methods receive the same options; each reads the keys it needs.
      # customerio_event_name reaching the transactional path is harmless --
      # Customerio::SendEmailRequest drops fields the App API does not define.
      method = deliver_via_customerio_event? ? DeliveryMethods::CustomerIoEvent : DeliveryMethods::CustomerIo
      message.delivery_method(method, options)
    else
      mail.delivery_method.settings.merge!(Settings::SMTP.settings)
    end
  end

  private

  # Data the Customer.io layout needs on every message, mirroring the block
  # layouts/mailer.html.erb renders at the bottom of each email. Resolved
  # through view_context so signed_up_with/app_url pick up the same helpers
  # and subforem-aware host the ERB layout uses.
  #
  # Emitted only where that block renders today, which takes all three guards
  # below: a recipient in @user, an action the ERB layout does not exclude,
  # and a view context that actually has AuthenticationHelper.
  def layout_message_data
    user = instance_variable_get(:@user)
    return {} if user.blank? || action_name == "magic_link"

    # DeviseMailer inherits from Devise::Mailer rather than ApplicationMailer,
    # so it renders without layouts/mailer.html.erb and without
    # AuthenticationHelper. Its security emails have never carried this footer
    # (note Devise's initialize_from_record still sets @user, so the ivar alone
    # is not a reliable signal) -- keep them as they are.
    context = view_context
    return {} unless context.respond_to?(:signed_up_with)

    {
      # "name" is here rather than in each mailer because seven templates greet
      # the recipient without otherwise needing a payload of their own.
      "name" => user.name,
      "signed_up_with_html" => context.signed_up_with(user),
      "notification_settings_url" => context.app_url(context.user_settings_path(:notifications))
    }
  end

  def deliver_via_customerio?
    return false unless ForemInstance.customerio_enabled?
    return false if mail.to.blank?

    if customerio_recipient
      FeatureFlag.enabled_for_user?(CUSTOMERIO_FLAG, customerio_recipient)
    else
      FeatureFlag.enabled?(CUSTOMERIO_FLAG)
    end
  end

  # Whether this message goes to a Customer.io campaign as a Track event rather
  # than to a transactional message. Only reached once deliver_via_customerio?
  # has already chosen Customer.io over SMTP: CUSTOMERIO_FLAG picks the
  # provider, the mailer's own declaration picks which Customer.io product
  # renders and sends. Both are per-message decisions the recipient's flag state
  # does not need to distinguish.
  #
  # The Track API authenticates separately from the App API, so a Forem holding
  # only the App key keeps every mailer on the transactional path -- which makes
  # the credentials the deploy-time switch, and means the campaign can be built
  # before anything is pointed at it.
  def deliver_via_customerio_event?
    return false if @customerio_delivery_options&.dig(:customerio_event_name).blank?

    ForemInstance.customerio_track_enabled?
  end

  # The flag check and Customer.io identifiers both key off mail.to.first:
  # all Forem mailers are single-recipient today.
  def customerio_recipient
    return @customerio_recipient if defined?(@customerio_recipient)

    @customerio_recipient = find_user_for_email if respond_to?(:find_user_for_email, true)
    @customerio_recipient ||= User.find_by(email: Array(mail.to).first.to_s.downcase)
  end

  # People in Customer.io are keyed by MLH Core user id (DEV profiles were
  # stitched via the dev:<id> anonymous id). Users are not keyed by email --
  # hold_until_linked waits for the id instead -- so email identifies
  # recipients who are not users, plus security mail to an account Core has
  # not linked (see hold_for_link?). A deleted user's mail is keyed by the id
  # captured before deletion (params[:customerio_id]) when there is one.
  def customerio_identifiers
    customerio_mlh_uid ? { id: customerio_mlh_uid } : { email: Array(mail.to).first }
  end

  # Mail for a user without an mlh identity waits for the link. Security mail
  # to a confirmed account waits only briefly, and not at all when the account
  # is outside the DEV -> Core sync (Core will never link it): after that it is
  # sent keyed by email. That can leave an email-keyed person in Customer.io
  # that Core never merges, but only for accounts Core has not linked, which
  # beats silently dropping a reset or confirmation link. Unconfirmed signups
  # still get the full hold: for them the signup race is real.
  def hold_for_link?
    return false unless customerio_recipient.present? && customerio_mlh_uid.blank?
    return true unless security_mail?

    customerio_recipient.core_sync_eligible? && link_hold_attempt < SECURITY_LINK_HOLD_ATTEMPTS
  end

  def security_mail?
    return false unless SECURITY_ACTIONS.include?(action_name)

    user = customerio_recipient
    return false if user.confirmed_at.blank?

    # A confirmed account only gets confirmation_instructions to confirm a new
    # address; resets and unlocks go to the address on file.
    address = action_name == "confirmation_instructions" ? user.unconfirmed_email : user.email
    address.present? && address.casecmp?(Array(mail.to).first.to_s)
  end

  def link_hold_attempt
    params.to_h.fetch(:customerio_link_hold, 0)
  end

  def customerio_mlh_uid
    return @customerio_mlh_uid if defined?(@customerio_mlh_uid)

    @customerio_mlh_uid =
      customerio_recipient ? Deliverable.customerio_id_for(customerio_recipient) : params.to_h[:customerio_id]
  end

  # A new user's mlh identity lands seconds after signup (76% within 5s, 97%
  # within 2m), but signup-time mail (confirmation, magic link) goes out first.
  # Keying that send by email would mint a Customer.io person Core's id-keyed
  # person never merges with, so skip it and re-run the same mailer call once
  # the link has had time to land. Users who never link are mostly ones Core
  # rejected (disposable domains, no email) or refused (a Core user already
  # linked to another DEV account); after ~1h they are dropped, not mailed.
  # Security mail is the exception (see hold_for_link?): its first hold also
  # asks Core to sync the account now, since nothing else may for days.
  def hold_until_linked
    message.perform_deliveries = false
    customerio_recipient.track!("user_updated") if security_mail? && link_hold_attempt.zero?
    attempt = link_hold_attempt + 1
    if attempt > CUSTOMERIO_LINK_HOLD_ATTEMPTS
      Rails.logger.warn(
        "[Deliverable] dropped #{self.class.name}##{action_name} for unlinked user #{customerio_recipient.id}",
      )
      return
    end

    self.class.with(params.to_h.merge(customerio_link_hold: attempt))
      .public_send(action_name, *@customerio_action_args)
      .deliver_later(wait: [2**attempt, 300].min.seconds)
  end
end
