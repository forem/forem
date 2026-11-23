module Notifications
  module Milestone
    ARTICLE_FINAL_PUBLICATION_TIME_FOR_MILESTONE = Time.zone.local(2019, 2, 25)

    class Send
      def self.call(...)
        new(...).call
      end

      # @param type [String] - "View" or "Reaction"
      # @param article [Object] - ActiveRecord Article object
      def initialize(type, article)
        @type = type
        @article = article
        @next_milestone = next_milestone
      end

      def call
        return unless should_send_milestone?

        user_gif_id = Constants::RandomGifs::IDS.sample
        org_gif_id = article.organization_id ? Constants::RandomGifs::IDS.sample : nil
        action = "Milestone::#{type}::#{@next_milestone}"

        if (sql = Notifications.milestone_insert_sql(
          article: article,
          action: action,
          user_gif_id: user_gif_id,
          org_gif_id: org_gif_id,
          now: Time.current,
        ))
          result = Notification.connection.exec_query(sql, "Notification Milestone Insert")
          if result.rows.any?
            ActiveRecord.after_all_transactions_commit do
              Notification.schedule_cleanup_for(article.user_id)
              Notifications::SyncEvents.sent_rows(result.rows.map(&:first))
            end
          end
          return
        end

        legacy_create_notifications(user_gif_id: user_gif_id, org_gif_id: org_gif_id)
      end

      private

      attr_reader :type, :article

      def legacy_create_notifications(user_gif_id:, org_gif_id:)
        create_notification({ user_id: article.user_id }, gif_id: user_gif_id)
        return unless article.organization_id
        return if Notification.exists?(
          organization_id: article.organization_id,
          notifiable_type: "Article",
          notifiable_id: article.id,
          action: "Milestone::#{type}::#{@next_milestone}",
        )

        create_notification({ organization_id: article.organization_id }, gif_id: org_gif_id)
      end

      def create_notification(hash_id, gif_id: Constants::RandomGifs::IDS.sample)
        Notification.create!({
          notifiable_id: article.id,
          notifiable_type: "Article",
          json_data: json_data(gif_id: gif_id),
          action: "Milestone::#{type}::#{@next_milestone}"
        }.merge(hash_id))
      end

      def json_data(gif_id: Constants::RandomGifs::IDS.sample)
        { article: Notifications.article_data(article), gif_id: gif_id }
      end

      def article_published_behind_time?
        article.published_at < ARTICLE_FINAL_PUBLICATION_TIME_FOR_MILESTONE
      end

      def should_send_milestone?
        return false if article_published_behind_time?

        threshold_exceeded = case type
                             when "View"
                               article.page_views_count > @next_milestone
                             when "Reaction"
                               article.public_reactions_count > @next_milestone
                             end
        return false unless threshold_exceeded

        !Notification.exists?(
          user_id: article.user_id,
          notifiable_type: "Article",
          notifiable_id: article.id,
          action: "Milestone::#{type}::#{@next_milestone}",
        )
      end

      def next_milestone
        case type
        when "View"
          milestones = [1024, 2048, 4096, 8192, 16_384, 32_768, 65_536, 131_072, 262_144, 524_288, 1_048_576]
          milestone_count = article.page_views_count
        when "Reaction"
          milestones = [64, 128, 256, 512, 1024, 2048, 4096, 8192]
          milestone_count = article.public_reactions_count
        end

        closest_number = milestones.min_by { |num| (milestone_count - num).abs }
        if milestone_count > closest_number
          closest_number
        else
          milestones[milestones.index(closest_number) - 1]
        end
      end
    end
  end
end
