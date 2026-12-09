class NotificationSubscriptionsController < ApplicationController
  def show
    result = if current_user
               notifiable_type = NotificationSubscription.normalize_notifiable_type(params[:notifiable_type])
               not_found unless notifiable_type

               NotificationSubscription.where(user_id: current_user.id, notifiable_id: params[:notifiable_id],
                                              notifiable_type: notifiable_type)
                 .first&.to_json(only: %i[config]) || { config: "not_subscribed" }
             end
    respond_to do |format|
      format.json { render json: result }
    end
  end

  # Client-side needs this to be idempotent-ish, return existing subscription instead
  # of raising uniqueness exception
  def create
    authorize :comment, :subscribe?

    subscription_config = params[:subscription_config].presence || "all_comments"
    subscriber = NotificationSubscriptions::Subscribe.call(current_user,
                                                           article_id: params[:article_id].presence,
                                                           comment_id: params[:comment_id].presence,
                                                           config: subscription_config)

    render json: subscriber, status: :ok
  end

  def destroy
    authorize :comment, :unsubscribe?
    unsubscriber = NotificationSubscriptions::Unsubscribe.call(current_user, params[:subscription_id])

    render json: unsubscriber, status: :ok
  end

  def upsert
    not_found unless current_user

    notifiable_type = NotificationSubscription.normalize_notifiable_type(params[:notifiable_type])
    not_found unless notifiable_type

    if params[:config] == "not_subscribed"
      authorize :comment, :unsubscribe?
      unsubscribe_notifiable(notifiable_type)
    else
      authorize :comment, :subscribe?
      notifiable = NotificationSubscription.find_visible_notifiable!(
        current_user,
        notifiable_type: notifiable_type,
        notifiable_id: params[:notifiable_id],
      )
      subscribe_notifiable(notifiable)
    end

    respond_to do |format|
      format.json { render json: @notification_subscription.persisted? }
      format.html { redirect_to request.referer }
    end
  end

  private

  def unsubscribe_notifiable(notifiable_type)
    @notification_subscription = NotificationSubscription.find_or_initialize_by(
      user_id: current_user.id,
      notifiable_id: params[:notifiable_id],
      notifiable_type: notifiable_type,
    )
    @notification_subscription.delete
    @notification_subscription.notifiable.update(receive_notifications: false) if current_user_author?
  end

  def subscribe_notifiable(notifiable)
    @notification_subscription = NotificationSubscription.find_or_initialize_by(
      user_id: current_user.id,
      notifiable_id: notifiable.id,
      notifiable_type: notifiable.class.name,
    )
    @notification_subscription.config = params[:config] || "all_comments"
    receive_notifications = params[:config] == "all_comments" && current_user_author?(notifiable)
    notifiable.update(receive_notifications: true) if receive_notifications
    save_subscription
  end

  # A concurrent upsert (e.g. a double click) can insert the same subscription between our
  # lookup and INSERT; update the row it created instead of failing the uniqueness validation
  # or raising on the unique index.
  def save_subscription
    return true if @notification_subscription.save

    errors = @notification_subscription.errors
    return false unless errors.count == 1 && errors.of_kind?(:user_id, :taken)

    update_concurrent_subscription
  rescue ActiveRecord::RecordNotUnique
    update_concurrent_subscription
  end

  def update_concurrent_subscription
    config = @notification_subscription.config
    @notification_subscription = NotificationSubscription.uncached do
      NotificationSubscription.find_by!(
        @notification_subscription.slice(:user_id, :notifiable_id, :notifiable_type),
      )
    end
    @notification_subscription.update(config: config)
  end

  def current_user_author?(notifiable = @notification_subscription.notifiable)
    # TODO: think of a better solution for handling mute notifications in dashboard / manage
    notifiable.present? && current_user.id == notifiable.user_id
  end
end
