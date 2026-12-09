class NotifyMailer < ApplicationMailer
  include Rails.application.routes.url_helpers

  has_history extra: lambda {
    {
      feedback_message_id: params[:feedback_message_id],
      utm_campaign: params[:email_type]
    }
  }, only: :feedback_message_resolution_email

  def new_reply_email
    @comment = params[:comment]
    sanitized_comment = ForemNative.sanitize_comment_email(@comment.processed_html)&.html_safe || # rubocop:disable Rails/OutputSafety
      ApplicationController.helpers.sanitize(@comment.processed_html, scrubber: CommentEmailScrubber.new)
    @truncated_comment = ApplicationController.helpers.truncate(sanitized_comment, length: 500, separator: " ",
                                                                                   omission: "...", escape: false)

    @user = @comment.parent_user
    return if @user.email.blank?
    return if RateLimitChecker.new.limit_by_email_recipient_address(@user.email)

    @unsubscribe = generate_unsubscribe_token(@user.id, :email_comment_notifications)
    add_unsubscribe_headers(@unsubscribe)

    # Don't send the email if there's no visible contents
    # Placed here to allow the preview to continue to work
    return if @truncated_comment.blank?

    customerio_delivery_options(
      transactional_message_id: "dev_new_reply_email",
      message_data: {
        "commenter_name" => @comment.user.name,
        "parent_type" => @comment.parent_type,
        "comment_html" => @truncated_comment,
        "comment_url" => URL.comment(@comment),
        "article_or_parent_title" => @comment.commentable&.title || "Content No Longer Available",
        "community_name" => Settings::Community.community_name(subforem_id: @subforem_id),
        "unsubscribe_url" => email_subscriptions_unsubscribe_url(ut: @unsubscribe)
      },
    )

    mail(to: @user.email,
         subject: I18n.t("mailers.notify_mailer.new_reply", name: @comment.user.name, type: @comment.parent_type))
  rescue StandardError => e
    Rails.error.report(e)
  end

  def new_follower_email
    follow = params[:follow]

    @user = follow.followable
    return if RateLimitChecker.new.limit_by_email_recipient_address(@user.email)

    @follower = follow.follower
    @unsubscribe = generate_unsubscribe_token(@user.id, :email_follower_notifications)
    add_unsubscribe_headers(@unsubscribe)

    customerio_delivery_options(
      transactional_message_id: "dev_new_follower_email",
      message_data: {
        "follower_name" => @follower.name,
        "follower_profile_url" => URL.user(@follower),
        # Mirrors the avatar and follower count new_follower_email.html.erb renders.
        "follower_profile_image_url" => ApplicationController.helpers.optimized_image_url(
          URL.local_image(@follower.profile_image), width: 150
        ),
        "followers_count" => @user.good_standing_followers_count,
        "community_name" => Settings::Community.community_name(subforem_id: @subforem_id),
        "unsubscribe_url" => email_subscriptions_unsubscribe_url(ut: @unsubscribe)
      },
    )

    mail(to: @user.email, subject: "#{@follower.name} #{subjects[__method__]}")
  end

  def new_mention_email
    @mention = params[:mention]
    @user = User.find(@mention.user_id)
    return if RateLimitChecker.new.limit_by_email_recipient_address(@user.email)

    @mentioner = User.find(@mention.mentionable.user_id)
    @mentionable = @mention.mentionable
    @mentionable_type = @mention.decorate.formatted_mentionable_type

    @unsubscribe = generate_unsubscribe_token(@user.id, :email_mention_notifications)
    add_unsubscribe_headers(@unsubscribe)

    customerio_delivery_options(
      transactional_message_id: "dev_new_mention_email",
      message_data: {
        "mentioner_name" => @mentioner.name,
        # new_mention_email.html.erb links the mentioner's name to their profile.
        "mentioner_profile_url" => URL.user(@mentioner),
        "mentionable_type" => @mentionable_type,
        "mention_url" => URL.url(@mention.mentionable.path, RequestStore.store[:subforem_domain]),
        # new_mention_email.html.erb quotes the comment itself for comment
        # mentions and links straight out for anything else; nil here is what
        # tells the Customer.io template which of the two it is looking at.
        "comment_html" => (@mentionable.processed_html if @mentionable.is_a?(Comment)),
        "community_name" => Settings::Community.community_name(subforem_id: @subforem_id),
        "unsubscribe_url" => email_subscriptions_unsubscribe_url(ut: @unsubscribe)
      },
    )

    mail(to: @user.email,
         subject: I18n.t("mailers.notify_mailer.new_mention", name: @mentioner.name, type: @mentionable_type))
  end

  def unread_notifications_email
    @user = params[:user]
    return if RateLimitChecker.new.limit_by_email_recipient_address(@user.email)

    @unread_notifications_count = @user.notifications.unread.count
    @unsubscribe = generate_unsubscribe_token(@user.id, :email_unread_notifications)
    add_unsubscribe_headers(@unsubscribe)
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)
    subject = I18n.t("mailers.notify_mailer.unread_notifications", count: @unread_notifications_count,
                                                                   community: community_name)

    customerio_delivery_options(
      transactional_message_id: "dev_unread_notifications_email",
      message_data: {
        "unread_count" => @unread_notifications_count,
        "notifications_url" => URL.url("/notifications", RequestStore.store[:subforem_domain]),
        "community_name" => community_name,
        "unsubscribe_url" => email_subscriptions_unsubscribe_url(ut: @unsubscribe)
      },
    )

    mail(to: @user.email, subject: subject)
  end

  def video_upload_complete_email
    @article = params[:article]
    @user = @article.user

    customerio_delivery_options(
      transactional_message_id: "dev_video_upload_complete",
      message_data: {
        "article_title" => @article.title,
        "article_url" => "#{ApplicationController.helpers.article_url(@article)}/edit"
      },
    )

    mail(to: @user.email, subject: I18n.t("mailers.notify_mailer.video_upload"))
  end

  def new_badge_email
    @badge_achievement = params[:badge_achievement]
    @user = @badge_achievement.user
    @badge = @badge_achievement.badge
    @unsubscribe = generate_unsubscribe_token(@user.id, :email_badge_notifications)
    add_unsubscribe_headers(@unsubscribe)
    badge_description = @badge.description if @badge_achievement.include_default_description

    customerio_delivery_options(
      transactional_message_id: "dev_new_badge_email",
      message_data: {
        "badge_name" => @badge.title,
        "badge_description" => badge_description,
        "badge_image_url" => @badge.badge_image_url,
        # Already-rendered HTML (BadgeAchievement#render_rewarding_context_message_html),
        # italicised by new_badge_email.html.erb when a rewarder left a note.
        "rewarding_context_message_html" => @badge_achievement.rewarding_context_message.presence,
        # Target of the "Check out your profile" CTA, the email's only call to action.
        "profile_url" => URL.user(@user),
        "unsubscribe_url" => email_subscriptions_unsubscribe_url(ut: @unsubscribe)
      },
    )

    mail(to: @user.email, subject: I18n.t("mailers.notify_mailer.new_badge"))
  end

  # Celebrates a post or comment being picked as a gem (a favorite) and, for
  # members who spend earned gems, invites them to pass the one they just
  # earned on to someone else. Rendered by Forem rather than a Customer.io
  # template, so Customer.io recipients get this body as a passthrough send.
  def gem_received_email
    @favoritable = params[:favoritable]
    @user = @favoritable.user
    return if @user.email.blank?
    # Checked here as well as in the worker, because Deliverable#hold_until_linked
    # replays this action directly.
    return unless @user.notification_setting.email_badge_notifications
    return if RateLimitChecker.new.limit_by_email_recipient_address(@user.email)

    @comment = @favoritable.is_a?(Comment)
    use_favoritable_subforem_context
    @title = (@comment ? @favoritable.commentable&.title : @favoritable.title).presence ||
      I18n.t("mailers.notify_mailer.gem_received.untitled")
    @favoritable_url = @comment ? URL.comment(@favoritable) : URL.article(@favoritable)
    # Community leaders spend a refreshing allowance rather than earned gems,
    # so the gem they just earned does not change what they can give.
    @can_pay_forward = !@user.community_leader? && !@user.spam_or_suspended?
    @community_name = Settings::Community.community_name(subforem_id: @subforem_id)
    @unsubscribe = generate_unsubscribe_token(@user.id, :email_badge_notifications)
    add_unsubscribe_headers(@unsubscribe)

    subject_key = @comment ? "comment_subject" : "article_subject"
    mail(to: @user.email, subject: I18n.t("mailers.notify_mailer.gem_received.#{subject_key}"))
  end

  def feedback_response_email
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_feedback_response",
      message_data: {
        "community_name" => community_name
      },
    )

    mail(to: params[:email_to],
         subject: I18n.t("mailers.notify_mailer.feedback", community: community_name))
  end

  def feedback_message_resolution_email
    @user = User.find_by(email: params[:email_to])
    @email_body = params[:email_body]

    customerio_delivery_options(
      transactional_message_id: "dev_feedback_resolution",
      message_data: {
        "email_body" => @email_body
      },
    )

    mail(to: params[:email_to], subject: params[:email_subject])
  end

  def user_contact_email
    @user = User.find(params[:user_id])
    @email_body = params[:email_body]

    customerio_delivery_options(
      transactional_message_id: "dev_user_contact",
      message_data: {
        "email_body" => @email_body
      },
    )

    mail(to: @user.email, subject: params[:email_subject])
  end

  def account_deleted_email
    @name = params[:name]
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_account_deleted",
      message_data: {
        "name" => @name,
        "community_name" => community_name
      },
    )

    subject = I18n.t("mailers.notify_mailer.account_deleted", community: community_name)
    mail(to: params[:email], subject: subject)
  end

  def organization_deleted_email
    @name = params[:name]
    @org_name = params[:org_name]
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_organization_deleted",
      message_data: {
        "name" => @name,
        "org_name" => @org_name,
        "community_name" => community_name
      },
    )

    subject = I18n.t("mailers.notify_mailer.org_deleted", community: community_name)
    mail(to: params[:email], subject: subject)
  end

  def account_deletion_requested_email
    user = params[:user]
    @name = user.name
    @token = params[:token]
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_account_deletion_requested",
      message_data: {
        "name" => @name,
        "confirmation_url" => user_confirm_destroy_url(@token),
        "community_name" => community_name
      },
    )

    subject = I18n.t("mailers.notify_mailer.deletion_requested", community: community_name)
    mail(to: user.email, subject: subject)
  end

  def export_email
    attachment = params[:attachment]
    s3_key = params[:s3_key]
    ttl_seconds = params[:download_ttl_seconds]&.to_i
    @download_url = resolve_export_download_url(s3_key: s3_key, ttl_seconds: ttl_seconds)
    @download_expiry_text = format_export_download_expiry(
      ttl_seconds: ttl_seconds,
      expires_in_days: params[:download_expires_in_days],
    )
    @image_export_summary = params[:image_export_summary]&.symbolize_keys
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    if @download_url.blank? && attachment.present?
      attachments[Exporter::Service.export_filename] = attachment
    end

    if @download_url.present? || @image_export_summary.present?
      # Deliver via body passthrough when sending a presigned download link or
      # image export summary so Customer.io renders this body instead of the
      # attachment-only dev_export_email template. Disable click tracking when a
      # presigned download URL is present so signed S3 query strings are never rewritten.
      customerio_delivery_options(tracked: @download_url.blank?)
    else
      customerio_delivery_options(
        transactional_message_id: "dev_export_email",
        message_data: {
          "community_name" => community_name
        },
      )
    end

    mail(to: params[:email], subject: I18n.t("mailers.notify_mailer.export"))
  end

  def tag_moderator_confirmation_email
    @user = params[:user]
    @tag = params[:tag]
    @channel_slug = params[:channel_slug]
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_tag_mod_confirmation",
      message_data: {
        "tag_name" => @tag.name,
        "tag_url" => URL.tag(@tag),
        "community_moderation_url" => community_moderation_url,
        "community_name" => community_name
      },
    )

    subject = I18n.t("mailers.notify_mailer.moderator", tag_name: @tag.name)
    mail(to: @user.email, subject: subject)
  end

  def subforem_moderator_confirmation_email
    @user = params[:user]
    @subforem = params[:subforem]
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_subforem_mod_confirmation",
      message_data: {
        "subforem_domain" => @subforem.domain,
        "subforem_url" => "https://#{@subforem.domain}",
        "community_moderation_url" => community_moderation_url,
        "community_name" => community_name
      },
    )

    subject = I18n.t("mailers.notify_mailer.subforem_moderator", subforem_name: @subforem.domain)
    mail(to: @user.email, subject: subject)
  end

  def trusted_role_email
    @user = params[:user]
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_trusted_role",
      message_data: {
        "community_name" => community_name,
        "trusted_member_guide_url" => trusted_member_guide_url
      },
    )

    subject = I18n.t("mailers.notify_mailer.trusted", community: community_name)
    mail(to: @user.email, subject: subject)
  end

  def base_subscriber_role_email
    @user = params[:user]
    community_name = Settings::Community.community_name(subforem_id: @subforem_id)

    customerio_delivery_options(
      transactional_message_id: "dev_base_subscriber_role",
      message_data: {
        "community_name" => community_name
      },
    )

    subject = I18n.t("mailers.notify_mailer.base_subscriber", community: community_name)
    mail(to: @user.email, subject: subject)
  end

  def subjects
    {
      new_follower_email: I18n.t("mailers.notify_mailer.new_follower",
                                 community: Settings::Community.community_name(subforem_id: @subforem_id)).freeze
    }.freeze
  end

  private

  # setup_subforem_context resolves the community from the recipient before the
  # action runs, and gem_received_email has no recipient param. Brand the email
  # for the community where the gem was given, falling back to the author's.
  def use_favoritable_subforem_context
    return if Subforem.disabled_by_env?

    subforem_id = @comment ? @favoritable.commentable.try(:subforem_id) : @favoritable.subforem_id
    @subforem_id = subforem_id || @user.onboarding_subforem_id || @subforem_id
    @subforem_domain = determine_subforem_domain(@subforem_id)
    ActionMailer::Base.default_url_options[:host] = @subforem_domain
  end

  # Mirrors the conditional "Trusted Member Guide" link rendered by
  # trusted_role_email.html.erb -- only present when a "trusted-member" Page
  # exists -- so the Customer.io template can reproduce the same condition.
  def trusted_member_guide_url
    return unless Page.find_by(slug: "trusted-member")

    ApplicationController.helpers.app_url("trusted-member")
  end

  def resolve_export_download_url(s3_key:, ttl_seconds:)
    if s3_key.present? && Exporter::S3Storage.valid_key?(s3_key)
      ttl = ttl_seconds&.positive? ? ttl_seconds : Exporter::S3Storage.default_ttl
      Exporter::S3Storage.presigned_get_url(s3_key, expires_in: ttl)
    else
      params[:download_url]
    end
  end

  def format_export_download_expiry(ttl_seconds:, expires_in_days:)
    if ttl_seconds&.positive?
      return format_ttl_seconds(ttl_seconds)
    end

    return if expires_in_days.blank?

    I18n.t("mailers.notify_mailer.export_email.download_expires", count: expires_in_days)
  end

  def format_ttl_seconds(ttl)
    if ttl >= 1.day && (ttl % 1.day).zero?
      I18n.t("mailers.notify_mailer.export_email.download_expires", count: ttl / 1.day)
    elsif ttl >= 1.hour && (ttl % 1.hour).zero?
      I18n.t("mailers.notify_mailer.export_email.download_expires_hours", count: ttl / 1.hour)
    elsif ttl >= 1.minute && (ttl % 1.minute).zero?
      I18n.t("mailers.notify_mailer.export_email.download_expires_minutes", count: ttl / 1.minute)
    else
      I18n.t("mailers.notify_mailer.export_email.download_expires_seconds", count: ttl)
    end
  end
end
