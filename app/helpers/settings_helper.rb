module SettingsHelper
  SETTINGS_ICONS = {
    "Profile" => "user-line", "Customization" => "palette-line", "Notifications" => "bell",
    "Account" => "lock", "Organization" => "organization", "Extensions" => "tools-line"
  }.freeze

  # The editor and billing return URL are reachable without adding new top-level tabs.
  def settings_section(tab)
    return "extensions" if tab == "response-templates"
    return "account" if tab == "billing"
    return "organization" if tab == "org-admin"

    tab
  end

  def personal_settings_links
    Constants::Settings::TAB_LIST.map do |tab|
      slug = tab.parameterize
      [slug, t("views.settings.tab.#{tab}"), user_settings_path(slug), SETTINGS_ICONS.fetch(tab)]
    end
  end

  # Only index destinations available to every account. The browser adds the
  # actual fields on the open tab, including any role-specific settings.
  def settings_search_sections
    themes = Users::Setting.config_themes.keys.map { |theme| "custom.themes.#{theme}" }
    sections = {
      "profile" => { "account-details" => %w[group.user], "basic" => %w[group.Basic],
                     "branding" => %w[group.Branding] },
      "customization" => { "appearance" => %w[custom.appearance custom.theme custom.font custom.navbar] + themes,
                           "content" => %w[custom.content custom.feed_ai_preference custom.level],
                           "sponsors" => %w[custom.sponsor], "announcements" => %w[custom.announce],
                           "relocation" => %w[custom.subforem_reassignment] },
      "notifications" => { "email" => %w[notifications.email], "mobile" => %w[notifications.mobile],
                           "general" => %w[notifications.general] },
      "account" => { "password-settings" => %w[password.heading], "emails" => %w[account.emails],
                     "export" => %w[account.export.heading], "danger" => %w[account.delete.heading danger] },
      "organization" => { "join" => %w[org.join.heading], "create" => %w[org.create.heading] },
      "extensions" => { "rss-feeds" => %w[extensions.rss.heading],
                        "comment-templates" => %w[extensions.comment.heading],
                        "api" => %w[extensions.api.heading] }
    }.transform_values do |targets|
      targets.transform_values { |keys| keys.map { |key| t("views.settings.#{key}", community: community_name) } }
    end
    %w[name username email profile_image].each do |field|
      sections["profile"]["account-details"] << t("helpers.label.user.#{field}")
    end
    %w[bio location website].each do |field|
      sections["profile"]["basic"] << t("views.users.profile_fields.#{field}.label")
    end
    %w[newsletter digest_periodic follower_notifications badge_notifications mention_notifications].each do |field|
      sections["notifications"]["email"] << t("helpers.label.users_notification_setting.email_#{field}")
    end
    sections["notifications"]["mobile"] << t("helpers.label.users_notification_setting.mobile_comment_notifications")
    sections
  end

  def organization_settings_links(organization, local:)
    actor = FeatureFlag::Actor[organization]
    sections = [
      ["profile", t("views.settings.org.admin.details"), "organization"],
      ["social", t("views.organization_settings.social_links.heading"), "link"],
    ]
    if FeatureFlag.enabled?(:org_readme, actor)
      sections << ["pages-list", t("views.organization_settings.pages.heading"), "stack-line"]
      sections << ["directory-listing", t("directory.settings"), "list-unordered"]
      sections << ["related-tags", t("views.organization_settings.related_tags.heading"), "tag"]
    end
    sections << ["header-cta", t("views.organization_settings.header_cta.heading"), "cog"]
    sections << ["sidebar-cta", t("views.settings.org.admin.cta"), "post"]
    sections << ["members", t("views.settings.org.admin.members"), "group-2-line"]
    if FeatureFlag.enabled?(:org_verification, actor)
      sections << ["verification", t("views.organization_settings.verification.heading"), "verified"]
    end
    sections << ["invitations", t("views.organization_settings.sidebar.invitations"), "mail"]
    sections << ["danger", t("views.settings.danger"), "lock"]
    links = sections.map do |key, label, icon|
      path = if local
               "#section-#{key}"
             else
               organization_settings_path(organization.slug_in_database, anchor: "section-#{key}")
             end
      [key, label, path, icon]
    end
    if FeatureFlag.enabled?(:org_lead_forms, actor)
      links << ["leads", t("views.organization_settings.lead_forms.sidebar_link"),
                organization_lead_forms_path(organization.slug_in_database), "templates"]
    end
    links
  end

  def organization_member_actions(membership)
    return { cancel_invite: "/users/remove_from_org" } if membership.pending?
    return { make: "/users/add_org_admin", remove: "/users/remove_from_org" } unless membership.type_of_user == "admin"
    return {} if membership.user_id == current_user.id

    { revoke: "/users/remove_org_admin" }
  end

  def user_experience_labels
    [
      I18n.t("helpers.settings_helper.novice"),
      I18n.t("helpers.settings_helper.beginner"),
      I18n.t("helpers.settings_helper.mid_level"),
      I18n.t("helpers.settings_helper.advanced"),
      I18n.t("helpers.settings_helper.expert"),
    ]
  end

  def user_experience_levels
    %w[1 3 5 8 10]
  end

  def smpt_options
    %i[user_name password address authentication domain port from_email_address reply_to_email_address].freeze
  end
end
