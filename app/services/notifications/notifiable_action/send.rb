# send notification about the action ("Published") that happened on a notifiable (Article)
module Notifications
  module NotifiableAction
    FOLLOWER_SEND_LIMIT = 10_000
    DAILY_UNTHROTTLED_ARTICLE_LIMIT = 2

    class Send
      def self.call(...)
        new(...).call
      end

      # @param notifiable [Article]
      # @param action [String] for now only "Published"
      def initialize(notifiable, action = nil)
        @notifiable = notifiable
        @action = action
      end

      delegate :user_data, :article_data, :organization_data, to: Notifications

      # Sends notifications to followers for a notifiable action and records the ContextNotification.
      def call
        return unless notifiable.is_a?(Article)

        send_limit = follower_send_limit
        if send_limit <= 0
          upsert_context_notification
          return
        end

        # If a user was mentioned in the article, they will have already received a mention.
        # We explicitly need to exclude them from the article_followers array if they already
        # have a mention in order to avoid sending a user multiple notifications for one article.
        user_ids_with_article_mentions = notifiable.mentions&.pluck(:user_id)

        # Co-authors receive their own notification, so exclude them here for the
        # same reason mentions are excluded: one notification per person per post.
        co_author_ids = Array.wrap(notifiable.co_author_ids).map(&:to_i)

        # Only follower ids are used below, so skip hydrating (and DISTINCT-sorting) full user rows.
        # Order by expression so PostgreSQL drives the join from fk_followables on follows instead of
        # scanning tmp_index_users_on_updated_at backwards across all users when send_limit is small.
        article_followers = User.select(:id, Arel.sql("(users.updated_at + INTERVAL '0 seconds') AS updated_at"))
          .joins("INNER JOIN follows ON follows.follower_id = users.id")
          .where("(follows.followable_id = ? AND follows.followable_type = ?)
                 OR (follows.followable_id = ? AND follows.followable_type = ?)",
                 notifiable&.user&.id, "User", notifiable&.organization&.id, "Organization")
          .where(follows: { subscription_status: "all_articles" })
          .where.not(id: (user_ids_with_article_mentions + co_author_ids + [notifiable.user]))
          .recently_active(send_limit)
          .reorder(Arel.sql("(users.updated_at + INTERVAL '0 seconds') DESC"))
          .distinct

        follower_ids = User.connection.select_values(article_followers.to_sql)
        return if follower_ids.empty?

        now = Time.current
        bulk_sql = Notifications.article_bulk_upsert_sql(
          user_ids: follower_ids,
          article: notifiable,
          action: action,
          now: now,
        )

        recipients = ActiveRecord::Base.transaction do
          written = if bulk_sql
                      Notifications.exec_bulk_upsert_returning_ids(bulk_sql)
                    else
                      legacy_upsert_notifications(follower_ids, now)
                    end

          upsert_context_notification
          written
        end

        Notifications::SyncEvents.sent(
          Notification.new(notifiable: notifiable, action: action, subforem_id: notifiable.subforem_id,
                           user_id: recipients.keys.first, json_data: json_data, notified_at: now),
          recipients: recipients,
        )
      end

      private

      attr_reader :notifiable, :action

      def json_data
        @json_data ||= begin
          data = {
            user: user_data(notifiable.user),
            article: article_data(notifiable)
          }
          data[:organization] = organization_data(notifiable.organization) if notifiable.organization_id
          data
        end
      end

      def legacy_upsert_notifications(follower_ids, now)
        notifications_attributes = follower_ids.map do |follower_id|
          {
            user_id: follower_id,
            notifiable_id: notifiable.id,
            notifiable_type: notifiable.class.name,
            subforem_id: notifiable.subforem_id,
            action: action,
            json_data: json_data,
            created_at: now,
            notified_at: now,
            updated_at: now
          }
        end

        Notification.upsert_all(
          notifications_attributes,
          unique_by: choose_upsert_index(action),
          returning: %i[user_id id],
        ).rows.to_h
      end

      # Computes the maximum number of followers to notify for this article.
      # For the 3rd+ non-status article published by the author within 24 hours,
      # caps notifications at the author's past-week article page views (unless published
      # under an organization with a positive baseline_score).
      #
      # @return [Integer]
      def follower_send_limit
        return FOLLOWER_SEND_LIMIT if notifiable.organization&.baseline_score.to_i.positive?

        author = notifiable.user
        return FOLLOWER_SEND_LIMIT unless author

        reference_time = notifiable.published_at || Time.current

        published_non_status_articles_past_day = author.articles
          .published
          .where.not(type_of: "status")
          .where(published_at: (reference_time - 1.day)..reference_time)
          .count

        return FOLLOWER_SEND_LIMIT if published_non_status_articles_past_day <= DAILY_UNTHROTTLED_ARTICLE_LIMIT

        past_week_views = author.articles
          .published
          .where("published_at >= ?", 1.week.ago)
          .sum(:page_views_count)

        [past_week_views, FOLLOWER_SEND_LIMIT].min
      end

      # Upserts a ContextNotification record marking the notifiable action as processed.
      def upsert_context_notification
        ContextNotification.upsert(
          {
            context_id: notifiable.id,
            context_type: notifiable.class.name,
            action: action
          },
          unique_by: :index_context_notification_on_context_and_action,
        )
      end

      # Selects the unique index name used for upserting Notification rows.
      #
      # @param action [String, nil]
      # @return [Symbol]
      def choose_upsert_index(action)
        return :index_notifications_on_user_notifiable_and_action_not_null if action.present?

        :index_notifications_on_user_notifiable_action_is_null
      end
    end
  end
end
