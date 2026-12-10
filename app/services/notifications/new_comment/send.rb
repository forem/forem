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

        recipient_ids = filter_visible_recipient_ids(user_ids.to_a)
        deliver_user_notifications(recipient_ids) if recipient_ids.any?

        # Send PNs using Rpush - respecting users' notification delivery settings
        targets = mobile_push_target_ids(recipient_ids)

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

        return unless comment.commentable.organization_id && publicly_visible?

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

      def deliver_user_notifications(recipient_ids)
        bulk_sql = Notifications.comment_bulk_upsert_sql(
          user_ids: recipient_ids,
          comment: comment,
          now: Time.current,
        )
        return legacy_create_user_notifications(recipient_ids) unless bulk_sql

        inserted_user_ids = execute_bulk_insert_with_fk_retry(recipient_ids, bulk_sql)
        return if inserted_user_ids.empty?

        # The raw bulk insert bypasses `after_commit :cleanup_old_notifications`.
        ActiveRecord.after_all_transactions_commit do
          inserted_user_ids.each do |user_id|
            Notification.schedule_cleanup_for(user_id)
          rescue StandardError => e
            Rails.logger.error("Failed to schedule notification cleanup for user #{user_id}: #{e.message}")
          end
        end
      end

      def execute_bulk_insert_with_fk_retry(recipient_ids, bulk_sql)
        exec_bulk_insert(bulk_sql)
      rescue ActiveRecord::InvalidForeignKey
        valid_ids = User.where(id: recipient_ids).ids
        return [] if valid_ids.empty?

        retry_sql = Notifications.comment_bulk_upsert_sql(user_ids: valid_ids, comment: comment, now: Time.current)
        unless retry_sql
          legacy_create_user_notifications(valid_ids)
          return []
        end

        exec_bulk_insert(retry_sql)
      end

      def exec_bulk_insert(sql)
        query = "#{sql} RETURNING \"user_id\""
        result = if Notification.connection.transaction_open?
                   Notification.transaction(requires_new: true) do
                     Notification.connection.exec_query(query, "Notification Bulk Upsert")
                   end
                 else
                   Notification.connection.exec_query(query, "Notification Bulk Upsert")
                 end
        result.rows.map { |row| row[0].to_i }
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

      def mobile_push_target_ids(recipient_ids)
        return [] if recipient_ids.empty?

        User.joins(:notification_setting)
          .where(id: recipient_ids, notification_setting: { mobile_comment_notifications: true }).ids
      end

      def publicly_visible?
        return @publicly_visible if defined?(@publicly_visible)

        @publicly_visible = NotificationSubscription.notifiable_visible_to?(comment, nil)
      end

      def filter_visible_recipient_ids(recipient_ids)
        return [] if recipient_ids.empty?
        return recipient_ids if publicly_visible?

        NotificationSubscription.visible_recipient_ids(
          comment,
          recipient_ids,
          publicly_visible: false,
        )
      end
    end
  end
end
