# send notifications about the new badge achievement
module Notifications
  module NewBadgeAchievement
    class Send
      def self.call(...)
        new(...).call
      end

      def initialize(badge_achievement)
        @badge_achievement = badge_achievement
      end

      delegate :user_data, to: Notifications

      def call
        if (sql = Notifications.badge_achievement_insert_sql(
          badge_achievement: badge_achievement,
          now: Time.current,
        ))
          result = Notification.connection.exec_query(sql, "Notification Badge Achievement Insert")
          notification = Notifications.instantiate_from_result(result)
          if notification
            ActiveRecord.after_all_transactions_commit do
              Notification.schedule_cleanup_for(badge_achievement.user_id)
              Notifications::SyncEvents.sent_rows([notification.id])
            end
            return notification
          end
        end

        legacy_create_notification
      end

      private

      attr_reader :badge_achievement

      def legacy_create_notification
        Notification.create(
          user_id: badge_achievement.user.id,
          notifiable_id: badge_achievement.id,
          notifiable_type: "BadgeAchievement",
          action: nil,
          json_data: json_data,
        )
      end

      def json_data
        description = badge_achievement.include_default_description ? badge_achievement.badge.description : nil
        {
          user: user_data(badge_achievement.user),
          badge_achievement: {
            badge_id: badge_achievement.badge_id,
            rewarding_context_message: badge_achievement.rewarding_context_message,
            badge: {
              title: badge_achievement.badge.title,
              description: description,
              badge_image_url: badge_achievement.badge.badge_image_url,
              credits_awarded: badge_achievement.badge.credits_awarded
            }
          }
        }
      end
    end
  end
end
