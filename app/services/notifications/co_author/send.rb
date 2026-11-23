# Notifies co-authors that a post they are credited on is live.
module Notifications
  module CoAuthor
    class Send
      ACTION = "CoAuthor".freeze

      def self.call(...)
        new(...).call
      end

      # @param article [Article]
      def initialize(article)
        @article = article
      end

      delegate :user_data, :article_data, :organization_data, to: Notifications

      def call
        return unless article.is_a?(Article)
        return unless article.published? && !article.scheduled? && article.type_of == "full_post"

        recipient_ids = Array.wrap(article.co_author_ids).map(&:to_i) - [article.user_id] - accepted_while_live_ids
        return if recipient_ids.empty?

        # Skip anyone already notified so re-publishing or an unrelated edit
        # does not notify the same co-author twice.
        already_notified = Notification.where(
          user_id: recipient_ids,
          notifiable_id: article.id,
          notifiable_type: "Article",
          action: ACTION,
        ).pluck(:user_id)

        pending_ids = recipient_ids - already_notified
        return if pending_ids.empty?

        existing_ids = User.where(id: pending_ids).ids
        return if existing_ids.empty?

        now = Time.current
        bulk_sql = Notifications.article_bulk_upsert_sql(
          user_ids: existing_ids,
          article: article,
          action: ACTION,
          now: now,
        )

        recipients = if bulk_sql
                       Notifications.exec_bulk_upsert_returning_ids(bulk_sql)
                     else
                       legacy_upsert_notifications(existing_ids, now)
                     end
        Notifications::SyncEvents.sent(
          Notification.new(notifiable: article, action: ACTION, subforem_id: article.subforem_id,
                           user_id: recipients.keys.first, json_data: json_data, notified_at: now),
          recipients: recipients,
        )
      end

      private

      attr_reader :article

      def legacy_upsert_notifications(user_ids, now)
        attributes = user_ids.map do |user_id|
          {
            user_id: user_id,
            notifiable_id: article.id,
            notifiable_type: "Article",
            subforem_id: article.subforem_id,
            action: ACTION,
            json_data: json_data,
            created_at: now,
            notified_at: now,
            updated_at: now
          }
        end

        # upsert rather than insert: a unique index covers
        # (user_id, notifiable_id, notifiable_type, action), and two publishes
        # racing would otherwise raise instead of no-opping.
        Notification.upsert_all(
          attributes,
          unique_by: :index_notifications_on_user_notifiable_and_action_not_null,
          returning: %i[user_id id],
        ).rows.to_h
      end

      # Co-authors who accepted an invitation to an already-published post learned about it from
      # the invitation itself, so a "published" notification on top would be redundant.
      def accepted_while_live_ids
        return [] if article.published_at.blank?

        article.co_author_invitations.accepted.where(responded_at: article.published_at..).pluck(:user_id)
      end

      def json_data
        data = {
          user: user_data(article.user),
          article: article_data(article)
        }
        data[:organization] = organization_data(article.organization) if article.organization_id
        data
      end
    end
  end
end
