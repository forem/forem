module Articles
  class PublishWorker
    include Sidekiq::Job

    sidekiq_options queue: :medium_priority, lock: :until_executing

    def perform
      # find published articles for which notifications were not set yet (so the context notifications were not created)
      published_articles = Article.where(published: true, published_at: 30.minutes.ago..Time.current)
        .where.missing(:context_notifications_published)
      published_articles.each do |article|
        # send slack notifications
        Slack::Messengers::ArticlePublished.call(article: article)
        # create mentions and notifications
        # Send notifications to any mentioned users, followed by any users who follow the article's author.
        Notification.send_to_mentioned_users_and_followers(article)
        # Mark as processed here, as status posts and posts without eligible followers are not marked elsewhere.
        ContextNotification.upsert(
          { context_id: article.id, context_type: "Article", action: "Published" },
          unique_by: :index_context_notification_on_context_and_action,
        )
      end
    end
  end
end
