module DataUpdateScripts
  # Enqueues lightweight `cached_user` refreshes for existing `base_subscriber` users
  # whose published articles still have stale `cached_user` snapshots.
  #
  # Former subscribers who lost the role before this deploy are intentionally out of
  # scope here to avoid a full unindexed text scan over `articles.cached_user` on the
  # high-priority `DataUpdateWorker` queue; ongoing removals are handled automatically
  # via `User#update_user_roles_cache`.
  class BackfillBaseSubscriberCachedUserOnArticles
    BATCH_SIZE = 500

    def run
      role_id = Role.where(name: "base_subscriber", resource_type: nil).pick(:id)
      return unless role_id

      last_user_id = 0
      loop do
        user_ids = User.joins(:roles)
          .where(roles: { id: role_id })
          .where("users.id > ?", last_user_id)
          .distinct
          .order(:id)
          .limit(BATCH_SIZE)
          .ids
        break if user_ids.empty?

        stale_user_ids = Article.published
          .where(user_id: user_ids)
          .where("cached_user IS NULL OR cached_user NOT LIKE ?", "%cached_base_subscriber?: true%")
          .distinct
          .pluck(:user_id)

        if stale_user_ids.any?
          Users::RefreshCachedUserOnArticlesWorker.perform_bulk(stale_user_ids.map { |id| [id] })
        end

        last_user_id = user_ids.last
      end
    end
  end
end
