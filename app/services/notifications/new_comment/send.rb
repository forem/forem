# send notifications about the new comment

module Notifications
  module NewComment
    class Send
      include ActionView::Helpers::TextHelper

      def self.call(...)
        new(...).call
      end

      def initialize(comment)
        @comment = comment
      end

      delegate :user_data, :comment_data, to: Notifications

      def call
        return if comment.score.negative?

        user_ids = Set.new(comment_user_ids + subscribed_notification_user_ids)
        user_ids.delete(comment.user_id)

        recipient_ids = user_ids.to_a
        if recipient_ids.any?
          bulk_sql = Notifications.comment_bulk_upsert_sql(
            user_ids: recipient_ids,
            comment: comment,
            now: Time.current,
          )
          if bulk_sql
            result = Notification.connection.exec_query("#{bulk_sql} RETURNING \"user_id\"", "Notification Bulk Upsert")
            inserted_user_ids = result.rows.map { |row| row[0].to_i }
            if inserted_user_ids.any?
              # The raw bulk insert bypasses `after_commit :cleanup_old_notifications`.
              ActiveRecord.after_all_transactions_commit do
                inserted_user_ids.each { |user_id| Notification.schedule_cleanup_for(user_id) }
              end
            end
          else
            legacy_create_user_notifications(recipient_ids)
          end
        end

        # Send PNs using Rpush - respecting users' notification delivery settings
        targets = User.joins(:notification_setting)
          .where(id: recipient_ids, notification_setting: { mobile_comment_notifications: true }).ids

        PushNotifications::Send.call(
          user_ids: targets,
          title: I18n.t("services.notifications.new_comment.new"),
          body: "#{I18n.t('views.notifications.comment.commented_html', user: comment.user.username,
                                                                        title: comment.commentable.title.strip)}:\n" \
                "#{strip_tags(comment.processed_html).strip}",
          payload: {
            url: URL.url(comment.path),
            type: "new comment"
          },
        )

        return unless comment.commentable.organization_id

        Notification.create(
          organization_id: comment.commentable.organization_id,
          notifiable_id: comment.id,
          notifiable_type: comment.class.name,
          action: nil,
          json_data: build_json_data,
        )
        # no push notifications for organizations yet
      end

      private

      attr_reader :comment

      def build_json_data
        @build_json_data ||= {
          user: user_data(comment.user),
          comment: comment_data(comment)
        }
      end

      def legacy_create_user_notifications(recipient_ids)
        json_data = build_json_data
        recipient_ids.each do |user_id|
          Notification.create(
            user_id: user_id,
            notifiable_id: comment.id,
            notifiable_type: comment.class.name,
            subforem_id: comment.commentable.subforem_id,
            action: nil,
            json_data: json_data,
          )
        end
      end

      def subscribed_notification_user_ids
        configs = ["all_comments"]
        configs << "top_level_comments" if comment.ancestry.blank?
        configs << "only_author_comments" if comment.user_id == comment.commentable.user_id

        NotificationSubscription
          .where(notifiable_id: comment.commentable_id, notifiable_type: "Article", config: configs)
          .pluck(:user_id)
      end

      def comment_user_ids
        return [] if comment.ancestry.blank?

        comment.ancestors.where(receive_notifications: true).pluck(:user_id)
      end
    end
  end
end
