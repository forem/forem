module DashboardsHelper
  # Both navigation controls use the same URLs and selected section.
  # The keys also identify the counters returned by Dashboards::Metrics.
  def dashboard_navigation
    @dashboard_navigation ||= begin
      links = [
        [:posts, dashboard_path, "post"],
        [:series, user_series_path(current_user.username), "stack-line"],
        [:followers, "/dashboard/user_followers", "group-2-line"],
        [:following_tags, dashboard_following_tags_path, "tag"],
        [:following_users, dashboard_following_users_path, "user-line"],
        [:following_orgs, dashboard_following_organizations_path, "organization"],
        [:analytics, dashboard_analytics_path, "analytics"],
      ]
      links << [:org_analytics, nil, "team"] if dashboard_organizations.present?
      links << [:feed_imports, dashboard_feed_imports_path, "refresh"]
      links << [:gems, dashboard_gems_path, "gem"] if FeatureFlag.enabled?(:community_favorites)
      links << [:hidden_tags, dashboard_hidden_tags_path, "eye-off"]
      links << [:agent_sessions, agent_sessions_path, "robot"]
      links << [:embed_pages, dashboard_embed_pages_path, "code"] if current_user.can_manage_embed_pages?
      if !current_user.actively_spam_or_suspended? && policy(:video).new?
        links << [:upload, new_video_path, "video-camera"]
      end
      links
    end
  end

  def desktop_dashboard_navigation
    return dashboard_navigation if policy(Article).has_existing_articles_or_can_create_new_ones?

    publishing_links = %i[posts series followers analytics]
    dashboard_navigation.reject { |key,| publishing_links.include?(key) }
  end

  # Every post shows the same three localized labels and icons.
  def dashboard_post_metrics
    @dashboard_post_metrics ||= { reactions: "heart", comments: "comment", views: "eye" }
      .map do |key, icon|
        label = t("views.dashboard.article.#{key}.title")
        [key, label, crayons_icon_tag(icon, width: 18, height: 18, aria_hidden: true)]
      end
  end

  def dashboard_count_label(count)
    return count if count < 1_000

    number_with_delimiter(count, delimiter: t("views.dashboard.number_format.delimiter"))
  end

  def dashboard_stat_count(count)
    return t("views.dashboard.article.views.lt_25") if count.nil?

    exact = dashboard_count_label(count)
    return exact if count < 100_000

    # Keep the precise value for assistive technology and the hover tooltip.
    short = number_to_human(count, units: t("views.dashboard.number_units"), format: "%n%u",
                                   separator: t("views.dashboard.number_format.separator"))
    safe_join([tag.span(short, title: exact, aria: { hidden: true }), tag.span(exact, class: "screen-reader-only")])
  end

  def dashboard_organizations
    @dashboard_organizations ||= current_user.admin_organizations.load
  end

  def dashboard_section(state)
    { "show" => :posts, "following_organizations" => :following_orgs,
      "following_podcasts" => :following_pods }.fetch(state, state.to_s.to_sym)
  end

  def dashboard_analytics_context_path(user:, organization:)
    return dashboard_analytics_org_path(organization.id) if organization
    return if user && user != current_user

    dashboard_analytics_path
  end

  def dashboard_metrics_path(state, user:, organization:)
    return dashboard_sidebar_path(format: :json) unless state == "show"

    # Request the same authorized dashboard as HTML, without presentation filters.
    options = { only_path: true, format: :json, state: params[:state] }
    options[:username] = user.username if user != current_user
    if organization
      options[:which] = "organization"
      options[:org_id] = organization.id
    end
    url_for(request.path_parameters.merge(options))
  end
end
