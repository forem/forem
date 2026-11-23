#  @note When we destroy the related user, it's using dependent:
#        :delete for the relationship.  That means no before/after
#        destroy callbacks will be called on this object.
class Notification < ApplicationRecord
  belongs_to :notifiable, polymorphic: true
  belongs_to :user, optional: true
  belongs_to :organization, optional: true

  validates :user_id, presence: true, if: proc { |notification| notification.organization_id.nil? }
  validates :organization_id, presence: true, if: proc { |notification| notification.user_id.nil? }
  validates :user_id, uniqueness: { scope: %i[organization_id notifiable_id notifiable_type action] }

  # Set by services that create many rows at once and report them together.
  attr_accessor :skip_sync_event

  before_create :mark_notified_at_time
  after_commit :cleanup_old_notifications, on: :create
  after_commit :send_sync_event, on: :create

  scope :for_published_articles, -> { where(notifiable_type: "Article", action: %w[Published CoAuthor]) }
  scope :for_comments, -> { where(notifiable_type: "Comment", action: nil) } # nil action means "not a reaction"
  scope :for_mentions, -> { where(notifiable_type: "Mention", action: nil) }
  scope :for_comments_and_mentions, -> { where(notifiable_type: %w[Comment Mention], action: nil) }

  scope :for_organization, ->(org_id) { where(organization_id: org_id, user_id: nil) }
  scope :for_organization_comments, lambda { |org_id|
    # nil action means "not a reaction"
    where(organization_id: org_id, notifiable_type: "Comment", action: nil, user_id: nil)
  }
  scope :for_organization_mentions, lambda { |org_id|
    where(organization_id: org_id, notifiable_type: "Mention", action: nil, user_id: nil)
  }
  scope :for_organization_comments_and_mentions, lambda { |org_id|
    where(organization_id: org_id, notifiable_type: %w[Comment Mention], action: nil, user_id: nil)
  }
  scope :unread, -> { where(read: false) }

  scope :from_subforem, lambda { |subforem_id = nil|
    return where(nil) if Subforem.disabled_by_env?

    subforem_id ||= RequestStore.store[:subforem_id]
    default_subforem_id = RequestStore.store[:default_subforem_id]
    if subforem_id.nil? && default_subforem_id.nil? && Subforem.cached_default_id.nil?
      where(nil)
    elsif subforem_id.present? && subforem_id == RequestStore.store[:root_subforem_id]
      # No additional conditions; just return the current scope
      where(nil)
    elsif [0, default_subforem_id].include?(subforem_id.to_i)
      where("notifications.subforem_id IN (?) OR notifications.subforem_id IS NULL",
            [nil, subforem_id, default_subforem_id.to_i])
    else
      where("notifications.subforem_id = ?", subforem_id)
    end
  }

  class << self
    def send_new_follower_notification(follow, is_read: false)
      return unless follow && Follow.need_new_follower_notification_for?(follow.followable_type)
      return if follow.followable_type == "User" && UserBlock.blocking?(follow.followable_id, follow.follower_id)

      follow_data = Notifications::NewFollower::FollowData.coerce(follow).to_h
      follower = User.find_by(id: follow.follower_id)
      if follower.registered_at > 48.hours.ago # Delay the job 60 minutes to check for spam users if new user
        Notifications::NewFollowerWorker.perform_in(1.hour, follow_data, is_read)
      else
        Notifications::NewFollowerWorker.perform_async(follow_data, is_read)
      end
    end

    def send_new_follower_notification_without_delay(follow, is_read: false)
      return unless follow && Follow.need_new_follower_notification_for?(follow.followable_type)
      return if follow.followable_type == "User" && UserBlock.blocking?(follow.followable_id, follow.follower_id)

      follow_data = Notifications::NewFollower::FollowData.coerce(follow).to_h
      Notifications::NewFollowerWorker.new.perform(follow_data, is_read)
    end

    def send_to_mentioned_users_and_followers(notifiable, _action = nil)
      return unless notifiable.is_a?(Article) && notifiable.published? && notifiable.type_of == "full_post"

      # We need to create associated mentions inline because they need to exist _before_ creating any
      # other Article-related notifications. This ensures that users will not receive a second notification for the
      # post being published if they have already received an initial notification about being @-mentioned in the post.
      Mentions::CreateAll.call(notifiable)

      # Kicks off a worker to send any notifications about the post being published, if necessary.
      Notification.send_to_followers(notifiable, "Published")

      # Credited co-authors are notified separately from followers.
      Notification.send_to_co_authors(notifiable)
    end

    def send_to_co_authors(notifiable, removed_user_ids = [])
      return unless notifiable.is_a?(Article)
      return if notifiable.co_author_ids.blank? && removed_user_ids.blank?

      Notifications::CoAuthorWorker.perform_async(notifiable.id, removed_user_ids)
    end

    def send_co_author_invitation_notification(invitation)
      Notifications::CoAuthorInvitationWorker.perform_async(invitation.id)
    end

    # Queues the notification asking a user to join an organization.
    #
    # @param membership [OrganizationMembership] the pending membership
    # @param inviter_id [Integer, nil]
    def send_organization_invitation_notification(membership, inviter_id = nil)
      Notifications::OrganizationInvitationWorker.perform_async(membership.id, inviter_id)
    end

    def send_to_followers(notifiable, action = nil)
      Notifications::NotifiableActionWorker.perform_async(notifiable.id, notifiable.class.name, action)
    end

    def send_new_comment_notifications_without_delay(comment)
      return if comment.commentable_type == "PodcastEpisode"
      return if UserBlock.blocking?(comment.commentable.user_id, comment.user_id)

      Notifications::NewComment::Send.call(comment)
    end

    def send_new_badge_achievement_notification(badge_achievement)
      Notifications::NewBadgeAchievementWorker.perform_async(badge_achievement.id)
    end

    def send_reaction_notification(reaction, receiver)
      return if reaction.skip_notification_for?(receiver)
      return if UserBlock.blocking?(receiver, reaction.user_id)

      Notifications::NewReactionWorker.perform_async(*reaction_notification_attributes(reaction, receiver))
    end

    def send_reaction_notification_without_delay(reaction, receiver)
      return if reaction.skip_notification_for?(receiver)
      return if UserBlock.blocking?(receiver, reaction.user_id)

      Notifications::NewReactionWorker.new.perform(*reaction_notification_attributes(reaction, receiver))
    end

    def send_mention_notification(mention)
      return if MentionDecorator.new(mention).mentioned_by_blocked_user?

      Notifications::MentionWorker.perform_async(mention.id)
    end

    def send_mention_notification_without_delay(mention)
      return if MentionDecorator.new(mention).mentioned_by_blocked_user?

      Notifications::NewMention::Send.call(mention) if mention
    end

    def send_welcome_notification(receiver_id, broadcast_id)
      Notifications::WelcomeNotificationWorker.perform_async(receiver_id, broadcast_id)
    end

    def send_moderation_notification(notifiable)
      return unless [Comment, Article].include?(notifiable.class)

      if notifiable.instance_of?(Comment) && UserBlock.blocking?(notifiable.commentable.user_id, notifiable.user_id)
        return
      end

      Notifications::CreateRoundRobinModerationNotificationsWorker.perform_async(notifiable.id, notifiable.class.to_s)
    end

    def send_tag_adjustment_notification(tag_adjustment)
      Notifications::TagAdjustmentNotificationWorker.perform_async(tag_adjustment.id)
    end

    def send_milestone_notification(type:, article_id:)
      Notifications::MilestoneWorker.perform_async(type, article_id)
    end

    def remove_all_by_action_without_delay(notifiable_ids:, notifiable_type:, action: nil)
      return unless %w[Article Comment Mention].include?(notifiable_type) && notifiable_ids.present?

      Notifications::RemoveAllByAction.call(Array.wrap(notifiable_ids), notifiable_type, action)
    end

    def remove_all(notifiable_ids:, notifiable_type:)
      return unless %w[Article Comment Mention].include?(notifiable_type) && notifiable_ids.present?

      Notifications::RemoveAllWorker.perform_async(notifiable_ids, notifiable_type)
    end

    def remove_all_without_delay(notifiable_ids:, notifiable_type:)
      return unless %w[Article Comment Mention].include?(notifiable_type) && notifiable_ids.present?

      Notifications::RemoveAllWorker.new.perform(notifiable_ids, notifiable_type)
    end

    def update_notifications(notifiable, action = nil)
      Notifications::UpdateWorker.perform_async(notifiable.id, notifiable.class.name, action)
    end

    def fast_destroy_old_notifications(destroy_before_timestamp = ENV.fetch("FAST_DESTROY_OLD_NOTIFICATIONS_DAYS", 85).to_i.days.ago)
      return if destroy_before_timestamp > 7.days.ago

      sql = <<-SQL.squish
        DELETE FROM notifications
        WHERE notifications.id IN (
          SELECT notifications.id
          FROM notifications
          WHERE created_at < ?
          LIMIT 50000
        )
      SQL

      notification_sql = Notification.sanitize_sql([sql, destroy_before_timestamp])

      BulkSqlDelete.delete_in_batches(notification_sql)
    end

    def fast_cleanup_older_than_100_for(user_id)
      comment_sql = <<-SQL.squish
        DELETE FROM notifications
        WHERE notifications.id IN (
          SELECT id FROM (
            SELECT id FROM notifications
            WHERE user_id = ? AND notifiable_type = 'Comment'
            ORDER BY created_at DESC
            OFFSET 100
            LIMIT 1000
          ) as sub
          LIMIT 50000
        )
      SQL

      non_comment_sql = <<-SQL.squish
        DELETE FROM notifications
        WHERE notifications.id IN (
          SELECT id FROM (
            SELECT id FROM notifications
            WHERE user_id = ? AND (notifiable_type != 'Comment' OR notifiable_type IS NULL)
            ORDER BY created_at DESC
            OFFSET 100
            LIMIT 1000
          ) as sub
          LIMIT 50000
        )
      SQL

      BulkSqlDelete.delete_in_batches(Notification.sanitize_sql([comment_sql, user_id]))
      BulkSqlDelete.delete_in_batches(Notification.sanitize_sql([non_comment_sql, user_id]))
    end

    # Sampled, cache-throttled scheduling of `Notifications::CleanupUserWorker`.
    # Used by the `after_commit` callback and by raw bulk-insert paths that bypass callbacks.
    def schedule_cleanup_for(user_id)
      return unless ENV["ENABLE_USER_NOTIFICATION_CLEANUP"] == "true"
      return unless user_id
      return unless rand(10).zero?

      return unless Rails.cache.write("cleanup_user_notifications_#{user_id}", 1, expires_in: 10.minutes,
                                                                                  unless_exist: true)

      Notifications::CleanupUserWorker.perform_async(user_id)
    end

    private

    def reaction_notification_attributes(reaction, receiver)
      reactable_data = Notifications::Reactions::ReactionData.coerce(reaction).to_h
      receiver_data = { "klass" => receiver.class.name, "id" => receiver.id }
      [reactable_data, receiver_data]
    end
  end

  def aggregated?
    action == "Reaction" || action == "Follow"
  end

  private

  def mark_notified_at_time
    self.notified_at = Time.current
  end

  # Reaction and follow rows re-aggregate, so their services debounce them instead.
  def send_sync_event
    return if skip_sync_event || aggregated?

    Notifications::SyncEvents.sent(self, recipients: { user_id => id })
  end

  def cleanup_old_notifications
    self.class.schedule_cleanup_for(user_id)
  end
end
