class NotificationsController < ApplicationController
  PERSONAL_FILTERS = %w[comments mentions posts reactions followers].freeze
  ORG_FILTERS = %w[org comments reactions followers].freeze

  # rubocop:disable Metrics/PerceivedComplexity
  # No authorization required because we provide authentication on notifications page
  def index
    unless user_signed_in?
      redirect_to new_magic_link_path and return
    end

    @user = user_to_view

    @initial_page_size = 8

    # NOTE: this controller is using offset based pagination by assuming that
    # the id of the last notification also corresponds to the newest `notified_at`
    # this might not be forever true but it's good enough for now
    if params[:offset]
      num = 30
      notified_at_offset = Notification.select(:notified_at).find(params[:offset])&.notified_at
    else
      num = @initial_page_size
    end

    org_scope = viewing_organization_scope?
    @notifications = if org_scope
                       organization_notifications
                     elsif params[:org_id].blank? && params[:filter].present?
                       filtered_notifications
                     else
                       @user.notifications
                     end
    # Wrap `notified_at` in an expression so high-volume accounts in `pg_stats.most_common_vals`
    # use the `user_id`/`organization_id` B-tree indexes + `Sort` rather than an unbounded
    # backward walk across the 4.76 GB global `index_notifications_on_notified_at` index.
    @notifications = @notifications.from_subforem.order(
      Arel.sql("(notifications.notified_at + INTERVAL '0 seconds') DESC"),
    )

    # if offset based pagination is invoked by the frontend code, we filter out all earlier ones
    if notified_at_offset
      @notifications = @notifications.where(
        "(notifications.notified_at + INTERVAL '0 seconds') < ?", notified_at_offset
      )
    end

    @notifications = @notifications.limit(num)

    @notifications = NotificationDecorator.decorate_collection(@notifications)

    @last_user_reaction, @last_user_comment = latest_activity_ids

    @organizations = @user.member_organizations.select(:id, :name) if @user.organizations
    @selected_organization = Organization.find(scalar_org_id) if org_scope
    @viewing_organization = @selected_organization.present?
    @active_filter = active_filter_for(org_scope)

    # The first call, the one coming from the browser URL bar will render the "index" view, which renders
    # the first few notifications. After that the JS frontend code (see `initNotification.js`)
    # will call this action again by sending the offset id for the last known notifications, the result
    # will be the partial rendering of only the list of notifications that will be attached to the DOM by JS
    if notified_at_offset
      render partial: "notifications_list"
    else
      # [@jeremyf] I added an explicit render.  Before adding the explicit render, we relied on the
      # implicit render cycle of Rails.  Which is fine, but it's very disarming to read `render
      # partial: "notifications_list" if notified_at_offset` as the last line of the method.
      #
      # My hope is that this explicit render removes at least one future head scratch.
      render "index"
    end
  end
  # rubocop:enable Metrics/PerceivedComplexity

  private

  # Fetch both cache-key components in one round trip. Keep + 0 inside MAX so
  # PostgreSQL avoids a backward primary-key scan for users with no recent activity.
  def latest_activity_ids
    reaction_id = @user.reactions.select("MAX(reactions.id + 0)").to_sql
    comment_id = @user.comments.select("MAX(comments.id + 0)").to_sql
    ApplicationRecord.connection.select_rows("SELECT (#{reaction_id}), (#{comment_id})").first
  end

  def user_to_view
    if params[:username] && current_user.super_admin?
      User.find_by(username: params[:username])
    else
      current_user
    end
  end

  def normalized_filter
    params[:filter].to_s.downcase
  end

  def scalar_org_id
    params[:org_id] if params[:org_id].is_a?(String) && params[:org_id].present?
  end

  def viewing_organization_scope?
    scalar_org_id.present? && allowed_user?
  end

  def active_filter_for(org_scope)
    if org_scope
      ORG_FILTERS.include?(normalized_filter) ? normalized_filter : "org"
    elsif params[:org_id].blank? && PERSONAL_FILTERS.include?(normalized_filter)
      normalized_filter
    end
  end

  def filtered_notifications
    case normalized_filter
    when "posts"
      @user.notifications.for_published_articles
    when "comments"
      @user.notifications.for_comments_and_mentions
    when "mentions"
      # Wrap `notifiable_type` so PostgreSQL uses the user-scoped `action IS NULL` partial index
      # rather than scanning all global Mention rows via `index_notifications_on_notifiable_type`.
      @user.notifications.where(action: nil).where("(notifications.notifiable_type || '') = ?", "Mention")
    when "reactions"
      @user.notifications.where(action: "Reaction")
    when "followers"
      @user.notifications.where(action: "Follow")
    else
      @user.notifications
    end
  end

  def organization_notifications
    org_id = scalar_org_id

    case normalized_filter
    when "comments"
      Notification.for_organization_comments_and_mentions(org_id)
    when "reactions"
      Notification.for_organization(org_id).where(action: "Reaction")
    when "followers"
      Notification.for_organization(org_id).where(action: "Follow")
    else
      Notification.for_organization(org_id)
    end
  end

  def allowed_user?
    return false if scalar_org_id.blank?

    @user.org_member?(scalar_org_id) || @user.super_admin?
  end
end
