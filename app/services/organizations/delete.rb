module Organizations
  class Delete
    NOTIFICATIONS_BATCH_SIZE = 10_000

    def self.call(...)
      new(...).call
    end

    def initialize(org)
      @org = org
      @article_ids = org.article_ids
    end

    def call
      delete_notifications unless org.credits.exists?
      Organization.transaction do
        org.pages.embed_html.find_each(&:destroy!)
        org.destroy!
        articles_sync
      end
    end

    private

    attr_reader :org, :article_ids

    def delete_notifications
      sql = <<-SQL.squish
        DELETE FROM notifications
        WHERE notifications.id IN (
          SELECT notifications.id
          FROM notifications
          WHERE organization_id = ?
          LIMIT #{NOTIFICATIONS_BATCH_SIZE}
        )
      SQL
      notification_sql = Notification.sanitize_sql([sql, org.id])
      BulkSqlDelete.delete_in_batches(notification_sql)
    end

    def articles_sync
      return if article_ids.empty?

      # Syncs article cached organization
      Article.where(id: article_ids).update_all(cached_organization: nil)
    end
  end
end
