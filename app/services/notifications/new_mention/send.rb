module Notifications
  module NewMention
    class Send
      include ActionView::Helpers::TextHelper

      delegate :user_data, to: Notifications
      delegate :comment_data, to: Notifications
      delegate :article_data, to: Notifications

      def self.call(...)
        new(...).call
      end

      def initialize(mention)
        @mention = mention
      end

      def call
        return if skip_notification?

        create_mention_notification!

        # Send PNs using Rpush - respecting users' notificaton delivery settings
        return unless Users::NotificationSetting.find_by(user_id: mention.user_id)&.mobile_mention_notifications?

        target = mention.user_id
        message_key, mentionable_title =
          if mention.mentionable.is_a?(Article)
            ["views.notifications.mention.article_mobile", mention.mentionable.title.strip]
          else
            ["views.notifications.mention.comment_mobile", mention.mentionable.commentable.title.strip]
          end

        sanitized_body = strip_html_tags(mention.mentionable.processed_html).strip

        PushNotifications::Send.call(
          user_ids: [target],
          title: I18n.t("services.notifications.new_mention.new"),
          body: "#{I18n.t(
            message_key,
            user: mention.mentionable.user.username,
            title: mentionable_title, # For an article this should be title, for comment should be article's title
          )}:\n" \
              "#{sanitized_body}",
          payload: {
            url: URL.url(mention.mentionable.path),
            type: "new mention"
          },
        )
      end

      private

      attr_reader :mention

      def create_mention_notification!
        if (sql = Notifications.mention_insert_sql(mention: mention, now: Time.current))
          result = Notification.connection.exec_query(sql, "Notification Mention Insert")
          if result.rows.any?
            ActiveRecord.after_all_transactions_commit do
              Notification.schedule_cleanup_for(mention.user_id)
              Notifications::SyncEvents.sent_rows(result.rows.map(&:first))
            end
          end
          return
        end

        legacy_create_notification
      end

      def legacy_create_notification
        Notification.create(
          user_id: mention.user_id,
          notifiable_id: mention.id,
          notifiable_type: "Mention",
          subforem_id: mention.mentionable.subforem_id,
          action: nil,
          json_data: json_data,
        )
      end

      def strip_html_tags(html)
        return "" if html.nil?

        ForemNative.full_sanitize(html) || strip_tags(html)
      end

      def skip_notification?
        mention.mentionable.score.negative? ||
          Spam::Handler.active_spam_reaction_for?(reactable: mention.mentionable)
      end

      def json_data
        data = { user: user_data(mention.mentionable.user) }

        case mention.mentionable_type
        when "Comment"
          data[:comment] = comment_data(mention.mentionable)
        when "Article"
          data[:article] = article_data(mention.mentionable)
        end

        data
      end
    end
  end
end
