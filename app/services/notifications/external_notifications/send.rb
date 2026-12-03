module Notifications
  module ExternalNotifications
    class Send
      def self.call(...)
        new(...).call
      end

      # @param user_ids [Array<Integer>]
      # @param title [String] plain text
      # @param body_markdown [String]
      def initialize(user_ids:, title:, body_markdown:)
        @user_ids = user_ids
        @title = title
        @body_markdown = body_markdown
      end

      # @return [Array(ExternalNotification, Hash{Integer => Integer})] the new
      #   record, and each existing recipient's notification id by user id
      # @raise [ActiveRecord::RecordInvalid] when the title or body is invalid
      def call
        ActiveRecord::Base.transaction do
          external_notification = ExternalNotification.create!(title: title, body_markdown: body_markdown)
          [external_notification, insert_notifications(external_notification)]
        end
      end

      private

      attr_reader :user_ids, :title, :body_markdown

      def insert_notifications(external_notification)
        recipient_ids = User.where(id: user_ids).ids
        return {} if recipient_ids.empty?

        now = Time.current
        notification = { "title" => external_notification.title,
                         "processed_html" => external_notification.processed_html }
        rows = recipient_ids.map do |user_id|
          {
            user_id: user_id,
            notifiable_id: external_notification.id,
            notifiable_type: "ExternalNotification",
            json_data: { "notification" => notification },
            notified_at: now,
            created_at: now,
            updated_at: now
          }
        end
        Notification.insert_all(rows, returning: %i[user_id id]).rows.to_h
      end
    end
  end
end
