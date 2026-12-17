module RateLimitCheckerHelper
  def self.new_user_message(thing)
    timeframe = I18n.t("helpers.rate_limit_checker_helper.day", count: Settings::RateLimit.user_considered_new_days)
    I18n.t("helpers.rate_limit_checker_helper.general", thing: thing, timeframe: timeframe)
  end

  # @return [Hash<Symbol,Hash<Symbol,Object>>] Each element of the returning hash *must* have the
  #         following keys: `:min`, `:placeholder`, `:title`, `:description`, and `:enabled`.
  def configurable_rate_limits
    {
      published_article_creation: {
        enabled: true,
        min: 0,
        placeholder: 9,
        title: I18n.t("helpers.rate_limit_checker_helper.published.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.published.description")
      },
      published_article_creation_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 30,
        title: I18n.t("helpers.rate_limit_checker_helper.published_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.published_window.description")
      },
      published_article_antispam_creation: {
        enabled: true,
        min: 0,
        placeholder: 1,
        title: I18n.t("helpers.rate_limit_checker_helper.antispam.title"),
        description: RateLimitCheckerHelper.new_user_message(I18n.t("helpers.rate_limit_checker_helper.thing.posts"))
      },
      published_article_antispam_creation_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 300,
        title: I18n.t("helpers.rate_limit_checker_helper.antispam_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.antispam_window.description")
      },
      article_update: {
        enabled: true,
        min: 1,
        placeholder: 30,
        title: I18n.t("helpers.rate_limit_checker_helper.update.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.update.description")
      },
      image_upload: {
        enabled: true,
        min: 0,
        placeholder: 9,
        title: I18n.t("helpers.rate_limit_checker_helper.upload.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.upload.description")
      },
      api_image_upload: {
        enabled: true,
        min: 0,
        placeholder: 10,
        title: I18n.t("helpers.rate_limit_checker_helper.api_upload.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_upload.description")
      },
      api_image_upload_window_seconds: {
        enabled: true,
        min: 1,
        placeholder: 3600,
        title: I18n.t("helpers.rate_limit_checker_helper.api_upload_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_upload_window.description")
      },
      api_spam_report_creation: {
        enabled: true,
        min: 0,
        placeholder: 60,
        title: I18n.t("helpers.rate_limit_checker_helper.api_spam_report_creation.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_spam_report_creation.description")
      },
      api_spam_report_creation_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 3600,
        title: I18n.t("helpers.rate_limit_checker_helper.api_spam_report_creation_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_spam_report_creation_window.description")
      },
      api_badge_achievement_creation: {
        enabled: true,
        min: 0,
        placeholder: 1000,
        title: I18n.t("helpers.rate_limit_checker_helper.api_badge_achievement_creation.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_badge_achievement_creation.description")
      },
      api_badge_achievement_creation_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 3600,
        title: I18n.t("helpers.rate_limit_checker_helper.api_badge_achievement_creation_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_badge_achievement_creation_window.description")
      },
      api_feedback_message_resolution: {
        enabled: true,
        min: 0,
        placeholder: 2000,
        title: I18n.t("helpers.rate_limit_checker_helper.api_feedback_message_resolution.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_feedback_message_resolution.description")
      },
      api_feedback_message_resolution_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 3600,
        title: I18n.t("helpers.rate_limit_checker_helper.api_feedback_message_resolution_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_feedback_message_resolution_window.description")
      },
      api_flag_appeal_resolution: {
        enabled: true,
        min: 0,
        placeholder: 1000,
        title: I18n.t("helpers.rate_limit_checker_helper.api_flag_appeal_resolution.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_flag_appeal_resolution.description")
      },
      api_flag_appeal_resolution_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 3600,
        title: I18n.t("helpers.rate_limit_checker_helper.api_flag_appeal_resolution_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_flag_appeal_resolution_window.description")
      },
      api_user_spam_marking: {
        enabled: true,
        min: 0,
        placeholder: 500,
        title: I18n.t("helpers.rate_limit_checker_helper.api_user_spam_marking.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_user_spam_marking.description")
      },
      api_user_spam_marking_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 3600,
        title: I18n.t("helpers.rate_limit_checker_helper.api_user_spam_marking_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_user_spam_marking_window.description")
      },
      api_ai_image_generation: {
        enabled: true,
        min: 0,
        placeholder: 3,
        title: I18n.t("helpers.rate_limit_checker_helper.api_generation.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_generation.description")
      },
      api_ai_image_generation_window_seconds: {
        enabled: true,
        min: 1,
        placeholder: 86_400,
        title: I18n.t("helpers.rate_limit_checker_helper.api_generation_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.api_generation_window.description")
      },
      agent_session_presign: {
        enabled: true,
        min: 0,
        placeholder: 20,
        title: I18n.t("helpers.rate_limit_checker_helper.agent_session_presign.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.agent_session_presign.description")
      },
      agent_session_presign_window_seconds: {
        enabled: true,
        min: 1,
        placeholder: 3600,
        title: I18n.t("helpers.rate_limit_checker_helper.agent_session_presign_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.agent_session_presign_window.description")
      },
      user_update: {
        enabled: true,
        min: 1,
        placeholder: 5,
        title: I18n.t("helpers.rate_limit_checker_helper.user.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.user.description")
      },
      follow_count_daily: {
        enabled: true,
        min: 0,
        placeholder: 500,
        title: I18n.t("helpers.rate_limit_checker_helper.follow.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.follow.description")
      },
      reaction_creation: {
        enabled: true,
        min: 1,
        placeholder: 10,
        title: I18n.t("helpers.rate_limit_checker_helper.reaction.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.reaction.description")
      },
      feedback_message_creation: {
        enabled: true,
        min: 1,
        placeholder: 5,
        title: I18n.t("helpers.rate_limit_checker_helper.feedback.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.feedback.description")
      },
      flag_appeal_creation: {
        enabled: true,
        min: 1,
        placeholder: 3,
        title: I18n.t("helpers.rate_limit_checker_helper.flag_appeal.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.flag_appeal.description")
      },
      comment_creation: {
        enabled: true,
        min: 0,
        placeholder: 9,
        title: I18n.t("helpers.rate_limit_checker_helper.comment.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.comment.description")
      },
      comment_creation_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 30,
        title: I18n.t("helpers.rate_limit_checker_helper.comment_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.comment_window.description")
      },
      comment_antispam_creation: {
        enabled: true,
        min: 0,
        placeholder: 1,
        title: I18n.t("helpers.rate_limit_checker_helper.comment_antispam.title"),
        description: RateLimitCheckerHelper.new_user_message(I18n.t("helpers.rate_limit_checker_helper.thing.comments"))
      },
      comment_antispam_creation_window_seconds: {
        enabled: true,
        min: 1,
        max: Settings::RateLimit::MAX_CREATION_WINDOW_SECONDS,
        placeholder: 300,
        title: I18n.t("helpers.rate_limit_checker_helper.comment_antispam_window.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.comment_antispam_window.description")
      },
      mention_creation: {
        enabled: true,
        min: 0,
        placeholder: 7,
        title: I18n.t("helpers.rate_limit_checker_helper.mention.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.mention.description")
      },
      mention_antispam_creation: {
        enabled: true,
        min: 0,
        placeholder: 2,
        title: I18n.t("helpers.rate_limit_checker_helper.mention_antispam.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.mention_antispam.description")
      },
      mention_hourly_limit: {
        enabled: true,
        min: 0,
        placeholder: 20,
        title: I18n.t("helpers.rate_limit_checker_helper.mention_hourly.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.mention_hourly.description")
      },
      mention_antispam_hourly_limit: {
        enabled: true,
        min: 0,
        placeholder: 4,
        title: I18n.t("helpers.rate_limit_checker_helper.mention_antispam_hourly.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.mention_antispam_hourly.description")
      },
      organization_creation: {
        enabled: true,
        min: 1,
        placeholder: 1,
        title: I18n.t("helpers.rate_limit_checker_helper.organization.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.organization.description")
      },
      user_subscription_creation: {
        enabled: true,
        min: 0,
        placeholder: 3,
        title: I18n.t("helpers.rate_limit_checker_helper.subscription.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.subscription.description")
      },
      email_recipient: {
        enabled: true,
        min: 0,
        placeholder: 5,
        title: I18n.t("helpers.rate_limit_checker_helper.recipient.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.recipient.description")
      },
      send_email_confirmation: {
        enabled: true,
        min: 1,
        placeholder: 2,
        title: I18n.t("helpers.rate_limit_checker_helper.confirmation.title"),
        description: I18n.t("helpers.rate_limit_checker_helper.confirmation.description")
      }
    }
  end
end
