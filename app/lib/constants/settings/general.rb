module Constants
  module Settings
    module General
      IMAGE_PLACEHOLDER = "https://url/image.png".freeze

      def self.details
        {
          ahoy_tracking: {
            description: I18n.t("lib.constants.settings.general.ahoy_tracking.description")
          },
          customerio_cdp_enabled: {
            description: I18n.t("lib.constants.settings.general.customerio_cdp_enabled.description")
          },
          billboard_enabled_countries: {
            description: I18n.t("lib.constants.settings.general.billboard_enabled_countries.description")
          },
          contact_email: {
            description: I18n.t("lib.constants.settings.general.contact_email.description"),
            placeholder: "hello@example.com"
          },
          credit_prices_in_cents: {
            small: {
              description: I18n.t("lib.constants.settings.general.credit.small.description"),
              placeholder: ""
            },
            medium: {
              description: I18n.t("lib.constants.settings.general.credit.medium.description"),
              placeholder: ""
            },
            large: {
              description: I18n.t("lib.constants.settings.general.credit.large.description"),
              placeholder: ""
            },
            xlarge: {
              description: I18n.t("lib.constants.settings.general.credit.xlarge.description"),
              placeholder: ""
            }
          },
          favicon_url: {
            description: I18n.t("lib.constants.settings.general.favicon.description"),
            placeholder: IMAGE_PLACEHOLDER
          },
          ga_tracking_id: {
            description: I18n.t("lib.constants.settings.general.ga_tracking.description"),
            placeholder: ""
          },
          ga_analytics_4_id: {
            description: I18n.t("lib.constants.settings.general.ga_analytics_4.description"),
            placeholder: ""
          },
          cookie_banner_user_context: {
            description: I18n.t("lib.constants.settings.general.cookie_banner_user_context.description"),
            placeholder: "off"
          },
          coolie_banner_platform_context: {
            description: I18n.t("lib.constants.settings.general.coolie_banner_platform_context.description"),
            placeholder: "off"
          },
          health_check_token: {
            description: I18n.t("lib.constants.settings.general.health.description"),
            placeholder: I18n.t("lib.constants.settings.general.health.placeholder")
          },
          logo_png: {
            description: I18n.t("lib.constants.settings.general.logo_png.description"),
            placeholder: IMAGE_PLACEHOLDER
          },
          logo_svg: {
            description: I18n.t("lib.constants.settings.general.logo_svg.description"),
            placeholder: IMAGE_PLACEHOLDER
          },
          main_social_image: {
            description: I18n.t("lib.constants.settings.general.main_social.description"),
            placeholder: IMAGE_PLACEHOLDER
          },
          mailchimp_api_key: {
            description: I18n.t("lib.constants.settings.general.mailchimp_api.description"),
            placeholder: ""
          },
          mailchimp_newsletter_id: {
            description: I18n.t("lib.constants.settings.general.mailchimp_news.description"),
            placeholder: ""
          },
          mailchimp_tag_moderators_id: {
            description: I18n.t("lib.constants.settings.general.mailchimp_tag_mod.description"),
            placeholder: ""
          },
          mailchimp_community_moderators_id: {
            description: I18n.t("lib.constants.settings.general.mailchimp_mod.description"),
            placeholder: ""
          },
          mascot_image_url: {
            description: I18n.t("lib.constants.settings.general.mascot_image.description"),
            placeholder: IMAGE_PLACEHOLDER
          },
          mascot_user_id: {
            description: I18n.t("lib.constants.settings.general.mascot_user.description"),
            placeholder: "1"
          },
          meta_keywords: {
            description: "",
            placeholder: I18n.t("lib.constants.settings.general.meta_keywords.description")
          },
          onboarding_newsletter_content: {
            description: I18n.t("lib.constants.settings.general.onboarding_newsletter_content.description"),
            placeholder: I18n.t("lib.constants.settings.general.onboarding_newsletter_content.placeholder")
          },
          onboarding_newsletter_opt_in_head: {
            description: I18n.t("lib.constants.settings.general.onboarding_newsletter_opt_in_head.description"),
            placeholder: I18n.t("lib.constants.settings.general.onboarding_newsletter_opt_in_head.placeholder")
          },
          onboarding_newsletter_opt_in_subhead: {
            description: I18n.t("lib.constants.settings.general.onboarding_newsletter_opt_in_subhead.description"),
            placeholder: I18n.t("lib.constants.settings.general.onboarding_newsletter_opt_in_subhead.placeholder")
          },
          geos_with_allowed_default_email_opt_in: {
            description: I18n.t("lib.constants.settings.general.geos_with_allowed_default_email_opt_in.description"),
            placeholder: I18n.t("lib.constants.settings.general.geos_with_allowed_default_email_opt_in.placeholder")
          },
          geos_with_allowed_anonymous_tracking: {
            description: I18n.t("lib.constants.settings.general.geos_with_allowed_anonymous_tracking.description"),
            placeholder: I18n.t("lib.constants.settings.general.geos_with_allowed_anonymous_tracking.placeholder")
          },
          periodic_email_digest: {
            description: I18n.t("lib.constants.settings.general.periodic.description"),
            placeholder: 2
          },
          sidebar_tags: {
            description: I18n.t("lib.constants.settings.general.sidebar.description"),
            placeholder: I18n.t("lib.constants.settings.general.sidebar.placeholder")
          },
          stripe_api_key: {
            description: I18n.t("lib.constants.settings.general.stripe_api.description"),
            placeholder: "sk_live_...."
          },
          stripe_publishable_key: {
            description: I18n.t("lib.constants.settings.general.stripe_key.description"),
            placeholder: "pk_live_...."
          },
          suggested_tags: {
            description: I18n.t("lib.constants.settings.general.tags.description"),
            placeholder: I18n.t("lib.constants.settings.general.tags.placeholder")
          },
          twitter_hashtag: {
            description: I18n.t("lib.constants.settings.general.hashtag.description"),
            placeholder: I18n.t("lib.constants.settings.general.hashtag.placeholder")
          },
          video_encoder_key: {
            description: I18n.t("lib.constants.settings.general.video.description"),
            placeholder: ""
          },
          display_sidebar_onboarding_checklist: {
            description: I18n.t("lib.constants.settings.general.display_sidebar_onboarding_checklist.description")
          },
          enable_agent_sessions: {
            description: I18n.t("lib.constants.settings.general.enable_agent_sessions.description",
                                default: "Enable the Agent Sessions feature for uploading and embedding coding agent session transcripts.")
          },
          enable_ai_disclosure: {
            description: I18n.t("lib.constants.settings.general.enable_ai_disclosure.description",
                                default: "Allow authors to disclose AI tooling usage when publishing or editing posts.")
          },
          limit_post_creation_to_admins: {
            description: I18n.t("lib.constants.settings.general.limit_post_creation_to_admins.description")
          },
          limit_comment_creation_to_admins: {
            description: I18n.t("lib.constants.settings.general.limit_comment_creation_to_admins.description")
          },
          appeal_auto_unflag_threshold: {
            description: I18n.t("lib.constants.settings.general.appeal_auto_unflag_threshold.description"),
            placeholder: 1.01
          },
          agent_pages_enabled: {
            description: I18n.t("lib.constants.settings.general.agent_pages_enabled.description")
          },
          agent_pages_preview_enabled: {
            description: I18n.t("lib.constants.settings.general.agent_pages_preview_enabled.description")
          },
          agent_pages_enabled_user_agents: {
            description: I18n.t("lib.constants.settings.general.agent_pages_enabled_user_agents.description")
          },
          agent_pages_custom_user_agents: {
            description: I18n.t("lib.constants.settings.general.agent_pages_custom_user_agents.description"),
            placeholder: I18n.t("lib.constants.settings.general.agent_pages_custom_user_agents.placeholder")
          },
          agent_pages_html_user_agents: {
            description: I18n.t("lib.constants.settings.general.agent_pages_html_user_agents.description"),
            placeholder: I18n.t("lib.constants.settings.general.agent_pages_html_user_agents.placeholder")
          },
          agent_pages_allowed_path_prefixes: {
            description: I18n.t("lib.constants.settings.general.agent_pages_allowed_path_prefixes.description"),
            placeholder: I18n.t("lib.constants.settings.general.agent_pages_allowed_path_prefixes.placeholder")
          },
          agent_pages_ad_mode: {
            description: I18n.t("lib.constants.settings.general.agent_pages_ad_mode.description")
          },
          agent_pages_billboard_insert_after_paragraph: {
            description: I18n.t(
              "lib.constants.settings.general.agent_pages_billboard_insert_after_paragraph.description",
            ),
            placeholder: "2"
          },
          agent_pages_external_decision_url: {
            description: I18n.t("lib.constants.settings.general.agent_pages_external_decision_url.description"),
            placeholder: "https://partner.example.com/v1/decision"
          },
          agent_pages_external_confirm_url: {
            description: I18n.t("lib.constants.settings.general.agent_pages_external_confirm_url.description"),
            placeholder: "https://partner.example.com/v1/confirm"
          },
          agent_pages_external_decision_timeout_ms: {
            description: I18n.t("lib.constants.settings.general.agent_pages_external_decision_timeout_ms.description"),
            placeholder: "150"
          },
          agent_pages_external_provider_name: {
            description: I18n.t("lib.constants.settings.general.agent_pages_external_provider_name.description"),
            placeholder: "partner"
          },
          export_images_max_size_mb: {
            description: I18n.t("lib.constants.settings.general.export_images_max_size_mb.description"),
            placeholder: ::Settings::General::DEFAULT_EXPORT_IMAGES_MAX_SIZE_MB.to_s
          }
        }
      end
    end
  end
end
