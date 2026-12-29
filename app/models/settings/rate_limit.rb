module Settings
  class RateLimit < Base
    self.table_name = :settings_rate_limits

    # Upper bound for the creation windows, so a typo cannot make the count
    # query scan a huge range or send clients an absurd Retry-After.
    MAX_CREATION_WINDOW_SECONDS = 86_400
    CREATION_WINDOW_NUMERICALITY = {
      only_integer: true,
      greater_than: 0,
      less_than_or_equal_to: MAX_CREATION_WINDOW_SECONDS
    }.freeze

    setting :agent_session_creation, type: :integer, default: 5
    # Presigned agent session upload URLs are limited to N per configurable
    # window (fixed window starting at the first request). 0 disables presign.
    setting :agent_session_presign, type: :integer, default: 20,
                                    validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0 } }
    setting :agent_session_presign_window_seconds,
            type: :integer, default: 3600,
            validates: { numericality: { only_integer: true, greater_than: 0 } }
    setting :ai_image_generation, type: :integer, default: 5
    # API image endpoints are limited to N requests per configurable window
    # (fixed window starting at the first request). Setting a limit to 0
    # disables that endpoint entirely.
    setting :api_ai_image_generation, type: :integer, default: 3,
                                      validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0 } }
    setting :api_ai_image_generation_window_seconds,
            type: :integer, default: 86_400,
            validates: { numericality: { only_integer: true, greater_than: 0 } }
    setting :api_badge_achievement_creation,
            type: :integer, default: 1000,
            validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0 } }
    setting :api_badge_achievement_creation_window_seconds,
            type: :integer, default: 3600,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    setting :api_image_upload, type: :integer, default: 10,
                               validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0 } }
    setting :api_image_upload_window_seconds,
            type: :integer, default: 3600,
            validates: { numericality: { only_integer: true, greater_than: 0 } }
    setting :api_feedback_message_resolution,
            type: :integer, default: 2000,
            validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0 } }
    setting :api_feedback_message_resolution_window_seconds,
            type: :integer, default: 3600,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    setting :api_flag_appeal_resolution,
            type: :integer, default: 1000,
            validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0 } }
    setting :api_flag_appeal_resolution_window_seconds,
            type: :integer, default: 3600,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    setting :api_spam_report_creation, type: :integer, default: 60,
                                       validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0 } }
    setting :api_spam_report_creation_window_seconds,
            type: :integer, default: 3600,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    setting :api_user_spam_marking,
            type: :integer, default: 500,
            validates: { numericality: { only_integer: true, greater_than_or_equal_to: 0 } }
    setting :api_user_spam_marking_window_seconds,
            type: :integer, default: 3600,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    setting :article_update, type: :integer, default: 30
    setting :comment_antispam_creation, type: :integer, default: 1
    # The comment and published article limits count what a user created in the
    # last N seconds. These windows were hard coded (30 seconds for the standard
    # limits, 5 minutes for the new member ones) before they became settings.
    setting :comment_creation_window_seconds,
            type: :integer, default: 30,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    setting :comment_antispam_creation_window_seconds,
            type: :integer, default: 300,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    setting :published_article_creation_window_seconds,
            type: :integer, default: 30,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    setting :published_article_antispam_creation_window_seconds,
            type: :integer, default: 300,
            validates: { numericality: CREATION_WINDOW_NUMERICALITY }
    # Explicitly defaults to 7 to accommodate DEV Top 7 Posts
    setting :mention_creation, type: :integer, default: 7
    setting :mention_antispam_creation, type: :integer, default: 2
    setting :mention_hourly_limit, type: :integer, default: 20
    setting :mention_antispam_hourly_limit, type: :integer, default: 4
    setting :comment_creation, type: :integer, default: 9
    setting :email_recipient, type: :integer, default: 5
    setting :embed_page_creation, type: :integer, default: 5
    setting :embed_page_preview, type: :integer, default: 60
    setting :embed_page_update, type: :integer, default: 15
    setting :feedback_message_creation, type: :integer, default: 5
    setting :flag_appeal_creation, type: :integer, default: 3
    setting :follow_count_daily, type: :integer, default: 500
    setting :image_upload, type: :integer, default: 9
    setting :listing_creation, type: :integer, default: 1
    setting :organization_creation, type: :integer, default: 1
    setting :organization_invitation_daily, type: :integer, default: 3
    setting :organization_invitation_max_outstanding, type: :integer, default: 10
    setting :published_article_antispam_creation, type: :integer, default: 1
    setting :published_article_creation, type: :integer, default: 9
    setting :reaction_creation, type: :integer, default: 10
    setting :send_email_confirmation, type: :integer, default: 2
    setting :spam_trigger_terms, type: :array, default: []
    # Magnitude of negative net_score a LinkedDomain must reach before new
    # posts linking to it (from low-score authors) are auto-flagged as spam.
    setting :linked_domain_spam_score_threshold, type: :integer, default: 2000,
                                                 validates: { numericality: { only_integer: true, greater_than: 0 } }
    setting :user_considered_new_days, type: :integer, default: 3
    setting :user_subscription_creation, type: :integer, default: 3
    setting :user_update, type: :integer, default: 15

    # Moderation
    setting :internal_content_description_spec, type: :string
    setting :expanded_content_advisement_spec, type: :string

    # A helper function to determine if we should consider the user a "new" user.
    #
    # @note A "new" user is more likely to start spamming than an "old" user.
    #
    # @param user [User, UserDecorator]
    #
    # @return [Boolean]
    def self.user_considered_new?(user:)
      return true unless user
      return false unless user_considered_new_days.positive?

      user.created_at.after?(user_considered_new_days.days.ago)
    end

    # A helper function to determine if text is spammy.
    #
    # @param text [String] text to check for "spamminess"
    #
    # @return [TrueClass] if this is spammy
    # @return [FalseClass] if this isn't spammy
    def self.trigger_spam_for?(text:)
      terms = spam_trigger_terms
      return false if terms.empty?

      native = ForemNative.spam_text_matches_any_term_ci(text, terms)
      return native unless native.nil?

      legacy_trigger_spam_for?(text, terms)
    end

    def self.legacy_trigger_spam_for?(text, terms = spam_trigger_terms)
      regexp = Regexp.new("(#{terms.map { |term| Regexp.escape(term) }.join('|')})", true)
      regexp.match?(text)
    end
    private_class_method :legacy_trigger_spam_for?
  end
end
