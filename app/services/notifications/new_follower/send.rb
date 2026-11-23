# send notifications about the new followers
module Notifications
  module NewFollower
    class Send
      USER_COLUMNS = %i[id name username profile_image comments_count created_at].freeze
      private_constant :USER_COLUMNS

      def self.call(...)
        new(...).call
      end

      # @param follow_data [Hash]
      #   * :followable_id [Integer]
      #   * :followable_type [String] - "User" or "Organization"
      #   * :follower_id [Integer] - user id
      def initialize(follow_data, is_read: false)
        follow_data = FollowData.coerce(follow_data)
        @followable_id = follow_data.followable_id # fetch(:followable_id)
        @followable_type = follow_data.followable_type # fetch(:followable_type)
        @follower_id = follow_data.follower_id # fetch(:follower_id)
        @is_read = is_read
      end

      delegate :user_data, to: Notifications

      def call
        notification = upsert_notification
        sync(notification)
        notification
      end

      private

      attr_reader :followable_id, :followable_type, :follower_id, :is_read

      def upsert_notification
        recent_follows = Follow.non_suspended(followable_type, followable_id)
          .where(blocked: [false, true])
          .where("follows.created_at > ?", 24.hours.ago)
          .select(:id, :follower_id)
          .order(created_at: :desc)

        notification_params = { action: "Follow" }
        case followable_type
        when "User"
          notification_params[:user_id] = followable_id
        when "Organization"
          notification_params[:organization_id] = followable_id
        end

        followers = User.select(*USER_COLUMNS).where(id: recent_follows.map(&:follower_id)).to_a
        return Notification.find_by(notification_params)&.destroy if followers.empty?

        # we explicitly load the correct follow, to avoid incurring in the possibility of
        # two different follows created at the same time
        notifiable_follow = recent_follows.detect { |f| f.follower_id == @follower_id }
        # if this method is called after a ".stop_following" the follower_id won't be
        # present, hence, we load the most recent
        notifiable_follow ||= recent_follows.first
        primary_follower = follower(followers)

        now = Time.current
        if (sql = Notifications.follower_upsert_sql(
          followable_type: followable_type,
          followable_id: followable_id,
          notifiable_id: notifiable_follow.id,
          is_read: is_read,
          followers: followers,
          primary_follower: primary_follower,
          now: now,
        ))
          result = Notification.connection.exec_query(sql, "Notification Follower Upsert")
          notification = Notifications.instantiate_from_result(result)
          if notification
            inserted = result.first["_inserted"]
            if inserted && followable_type == "User"
              ActiveRecord.after_all_transactions_commit do
                Notification.schedule_cleanup_for(followable_id)
              end
            end
            return notification
          end
        end

        legacy_upsert_notification(notification_params, notifiable_follow, followers, primary_follower, now)
      end

      def sync(notification)
        return unless notification

        Notifications::SyncEvents.debounce(
          user_id: notification.user_id,
          notifiable_type: notification.notifiable_type,
          notifiable_id: notification.notifiable_id,
          action: notification.action,
        )
      end

      def legacy_upsert_notification(notification_params, notifiable_follow, followers, primary_follower, now)
        aggregated_siblings = followers.map { |f| user_data(f) }
        json_data = { user: user_data(primary_follower), aggregated_siblings: aggregated_siblings }
        notification = Notification.find_or_initialize_by(notification_params)
        notification.notifiable_id = notifiable_follow.id
        notification.notifiable_type = "Follow"
        notification.json_data = json_data
        notification.notified_at = now
        notification.read = is_read
        notification.save!
        notification
      end

      def follower(followers = nil)
        followers&.detect { |user| user.id == follower_id } || User.select(*USER_COLUMNS).find(follower_id)
      end
    end
  end
end
