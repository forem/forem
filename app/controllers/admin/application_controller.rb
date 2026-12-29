module Admin
  class ApplicationController < ApplicationController
    before_action :preload_current_user_roles
    before_action :authorize_admin
    before_action :assign_help_url
    after_action :verify_authorized

    HELP_URLS = {
      articles: "https://admin.forem.com/docs/forem-basics/posts",
      badges: "https://admin.forem.com/docs/forem-basics/badges",
      badge_achievements: "https://admin.forem.com/docs/forem-basics/badges",
      billboards: "https://admin.forem.com/docs/advanced-customization/billboards",
      feedback_messages: "https://admin.forem.com/docs/advanced-customization/reports",
      flag_appeals: "https://admin.forem.com/docs/advanced-customization/reports",
      html_variants: "https://admin.forem.com/docs/advanced-customization/html-variants",
      navigation_links: "https://admin.forem.com/docs/advanced-customization/navigation-links",
      organizations: "https://admin.forem.com/docs/managing-your-community/organization-pages",
      pages: "https://admin.forem.com/docs/forem-basics/pages",
      permissions: "https://admin.forem.com/docs/forem-basics/user-roles",
      podcasts: "https://admin.forem.com/docs/advanced-customization/content-manager/podcasts",
      settings: "https://admin.forem.com/docs/advanced-customization/config",
      tags: "https://admin.forem.com/docs/forem-basics/tags",
      users: "https://admin.forem.com/docs/forem-basics/user-roles",
      creator_settings: "https://admin.forem.com/docs/getting-started/first-user-registration"
    }.freeze

    protected

    # Preload current_user's roles once on read-only requests so Authorizer
    # checks reuse has_cached_role?, while mutations keep live DB role checks.
    def preload_current_user_roles
      return unless request.get? || request.head?

      current_user&.roles&.load
    end

    def authorization_resource
      self.class.name.sub("Admin::", "").sub("Controller", "").singularize.constantize
    end

    def authorize_admin
      ApplicationPolicy.require_user!(user: current_user)
      authorize(authorization_resource, :access?, policy_class: InternalPolicy)
    end

    def assign_help_url
      @help_url = HELP_URLS[controller_name.to_sym]
    end
  end
end
