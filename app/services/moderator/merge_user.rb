module Moderator
  class MergeUser < ManageActivityAndRoles
    # MLH identities are platform-provisioned links to MLH Core rather than
    # user-chosen social logins. Exclude them from the multi-identity safety
    # guard and duplicate-provider conflict check: when both accounts carry a
    # platform-managed identity, keep @keep_user's canonical link (and let the
    # `user_merged` event reconcile the accounts in Core); when only
    # @delete_user carries one, transfer it to @keep_user.
    PLATFORM_MANAGED_IDENTITY_PROVIDERS = %w[mlh].freeze

    def self.call(admin:, keep_user:, delete_user_id:, allow_multiple_identities: false)
      new(
        keep_user: keep_user,
        admin: admin,
        delete_user_id: delete_user_id,
        allow_multiple_identities: allow_multiple_identities,
      ).merge
    end

    attr_reader :keep_user, :admin, :delete_user_id

    def initialize(admin:, keep_user:, delete_user_id:, allow_multiple_identities: false) # rubocop:disable Lint/MissingSuper
      @keep_user = keep_user
      @admin = admin
      @delete_user = User.find(delete_user_id.to_i)
      @allow_multiple_identities = allow_multiple_identities
    end

    def merge
      raise StandardError, I18n.t("services.moderator.merge_user.same_user") if @delete_user.id == @keep_user.id

      reset_deduplication_state

      ActiveRecord::Base.transaction do
        handle_identities
        revoke_delete_user_access
        merge_content
        merge_follows
        merge_mentions
        merge_profile
        update_social
      end

      # The merged-away row is deleted, but this is a merge, not a GDPR
      # erasure — MLH Core merges the two accounts instead of erasing one.
      # Deleted in the background so the admin request doesn't time out.
      Users::DeleteWorker.perform_async(@delete_user.id, true, "merge")
      @keep_user.track!("user_merged", { "merged_forem_user_id" => @delete_user.id })
      Users::MergeSyncWorker.perform_async(@keep_user.id)
      refresh_deduplicated_caches

      EdgeCache::BustUser.call(@keep_user)
    end

    private

    def reset_deduplication_state
      @duplicate_reaction_reactables = []
      @duplicate_reaction_refresh_ids = []
      @duplicate_comment_keys = []
      @duplicate_comment_paths = []
      @duplicate_comment_commentables = Set.new
      @merged_article_notice_keys = []
      @merged_article_notice_paths = []
    end

    # The merged-away account is deleted in the background, so it's locked
    # first: with a random password (which also invalidates its sessions and
    # remember-me cookies) and no API keys, it can't create content in the
    # meantime that the deletion would then remove.
    def revoke_delete_user_access
      @delete_user.update_columns(
        locked_at: Time.current,
        encrypted_password: Devise::Encryptor.digest(User, SecureRandom.hex(32)),
      )
      @delete_user.api_secrets.delete_all
    end

    def handle_identities
      delete_providers = @delete_user.identities.pluck(:provider)
      return true if delete_providers.empty?

      keep_providers = @keep_user.identities.pluck(:provider)
      validate_user_identities!(delete_providers, keep_providers)

      duplicate_platform_providers =
        (delete_providers & keep_providers) & PLATFORM_MANAGED_IDENTITY_PROVIDERS
      if duplicate_platform_providers.any?
        @delete_user.identities.where(provider: duplicate_platform_providers).delete_all
      end

      if (delete_providers - duplicate_platform_providers).any?
        @delete_user.identities.update_all(user_id: @keep_user.id)
      end

      @keep_user.association(:identities).reset
      @delete_user.association(:identities).reset
      true
    end

    def validate_user_identities!(delete_providers, keep_providers)
      user_delete_providers = delete_providers - PLATFORM_MANAGED_IDENTITY_PROVIDERS
      user_keep_providers = keep_providers - PLATFORM_MANAGED_IDENTITY_PROVIDERS

      if !@allow_multiple_identities && user_delete_providers.size >= 2
        raise StandardError, I18n.t(
          "services.moderator.merge_user.multiple",
          providers: format_provider_names(user_delete_providers),
        )
      end

      duplicate_providers = user_delete_providers & user_keep_providers
      return if duplicate_providers.empty?

      raise StandardError, I18n.t(
        "services.moderator.merge_user.duplicate",
        providers: format_provider_names(duplicate_providers),
      )
    end

    def format_provider_names(providers)
      providers.uniq.sort.map { |provider| Authentication::Providers.official_name(provider) }.join(", ")
    end

    def update_social
      old_tu = @delete_user.twitter_username
      old_gu = @delete_user.github_username
      @delete_user.update_columns(twitter_username: nil, github_username: nil)
      @keep_user.update_columns(twitter_username: old_tu) if @keep_user.twitter_username.blank? && old_tu.present?
      @keep_user.update_columns(github_username: old_gu) if @keep_user.github_username.blank? && old_gu.present?
      @keep_user.touch(:profile_updated_at, :last_followed_at) # clears cache on sidebar
    end

    def merge_profile
      if @delete_user.github_repos.exists?
        @delete_user.github_repos.update_all(user_id: @keep_user.id)
        @keep_user.touch(:github_repos_updated_at)
      end
      merge_badge_achievements if @delete_user.badge_achievements.exists?

      @keep_user.update_columns(created_at: @delete_user.created_at) if @delete_user.created_at < @keep_user.created_at
    end

    def merge_badge_achievements
      @delete_user.badge_achievements
        .where(<<~SQL.squish, keep_user_id: @keep_user.id)
          NOT EXISTS (
            SELECT 1
            FROM badge_achievements AS existing
            INNER JOIN badges ON badges.id = existing.badge_id
            WHERE existing.user_id = :keep_user_id
              AND existing.badge_id = badge_achievements.badge_id
              AND badges.allow_multiple_awards = FALSE
          )
        SQL
        .update_all(user_id: @keep_user.id)
      @delete_user.badge_achievements.delete_all
      BadgeAchievement.counter_culture_fix_counts(where: { users: { id: @keep_user.id } })
    end

    def merge_follows
      outgoing_merged = merge_outgoing_follows
      incoming_merged = merge_incoming_follows
      return unless outgoing_merged || incoming_merged

      counts = @keep_user.follows.group(:followable_type).count
      @keep_user.update_columns(
        following_users_count: counts.fetch("User", 0),
        following_orgs_count: counts.fetch("Organization", 0),
        following_tags_count: counts.fetch("ActsAsTaggableOn::Tag", 0),
      )
    end

    def merge_outgoing_follows
      return false unless @delete_user.follows.exists?

      @delete_user.follows
        .where("NOT (follows.followable_type = 'User' AND follows.followable_id = :keep_user_id)",
               keep_user_id: @keep_user.id)
        .where(<<~SQL.squish, keep_user_id: @keep_user.id)
          NOT EXISTS (
            SELECT 1
            FROM follows AS existing
            WHERE existing.follower_id = :keep_user_id
              AND existing.follower_type = follows.follower_type
              AND existing.followable_id = follows.followable_id
              AND existing.followable_type = follows.followable_type
          )
        SQL
        .update_all(follower_id: @keep_user.id)
      @delete_user.follows.delete_all
      true
    end

    def merge_incoming_follows
      delete_user_followers = Follow.followable_user(@delete_user.id)
      return false unless delete_user_followers.exists?

      delete_user_followers
        .where("NOT (follows.follower_type = 'User' AND follows.follower_id = :keep_user_id)",
               keep_user_id: @keep_user.id)
        .where(<<~SQL.squish, keep_user_id: @keep_user.id)
          NOT EXISTS (
            SELECT 1
            FROM follows AS existing
            WHERE existing.followable_id = :keep_user_id
              AND existing.followable_type = follows.followable_type
              AND existing.follower_id = follows.follower_id
              AND existing.follower_type = follows.follower_type
          )
        SQL
        .update_all(followable_id: @keep_user.id)
      delete_sql = <<~SQL.squish
        DELETE FROM follows
        WHERE followable_id = ? AND followable_type = 'User'
        RETURNING follower_type, follower_id
      SQL
      deleted_rows = ActiveRecord::Base.connection.select_rows(
        ActiveRecord::Base.sanitize_sql_array([delete_sql, @delete_user.id]),
      )
      affected_follower_ids = deleted_rows.filter_map do |follower_type, follower_id|
        follower_id if follower_type == "User" && follower_id != @keep_user.id
      end.uniq
      recalculate_following_users_counts(affected_follower_ids) if affected_follower_ids.any?
      true
    end

    def recalculate_following_users_counts(follower_ids)
      follower_ids.each_slice(500) do |batch_ids|
        User.where(id: batch_ids).update_all(<<~SQL.squish)
          following_users_count = COALESCE(
            (SELECT COUNT(*)
             FROM follows
             WHERE follows.follower_id = users.id
               AND follows.follower_type = 'User'
               AND follows.followable_type = 'User'),
            0
          )
        SQL
      end
    end

    def merge_mentions
      return unless @delete_user.mentions.exists?

      @delete_user.mentions
        .where(<<~SQL.squish, keep_user_id: @keep_user.id)
          NOT EXISTS (
            SELECT 1
            FROM mentions AS existing
            WHERE existing.user_id = :keep_user_id
              AND existing.mentionable_id = mentions.mentionable_id
              AND existing.mentionable_type = mentions.mentionable_type
          )
        SQL
        .update_all(user_id: @keep_user.id)
      @delete_user.mentions.delete_all
    end

    def merge_content
      merge_comments if @delete_user.comments.exists?
      merge_reactions if @delete_user.reactions.exists?
      merge_articles if @delete_user.articles.exists?
      merge_article_notices if @delete_user.article_notices.exists?
    end

    def merge_reactions
      @delete_user.reactions
        .where(<<~SQL.squish, keep_user_id: @keep_user.id)
          NOT EXISTS (
            SELECT 1
            FROM reactions AS existing
            WHERE existing.user_id = :keep_user_id
              AND existing.reactable_id = reactions.reactable_id
              AND existing.reactable_type = reactions.reactable_type
              AND existing.category = reactions.category
          )
        SQL
        .update_all(user_id: @keep_user.id)

      duplicate_reactables, user_reactable_deltas = collect_duplicate_reaction_metadata
      @delete_user.reactions.delete_all
      @keep_user.update_column(:reactions_count, @keep_user.reactions.count)
      recalculate_reactable_reaction_counts(duplicate_reactables, user_reactable_deltas) if duplicate_reactables.any?
    end

    def collect_duplicate_reaction_metadata
      duplicate_reactables = @delete_user.reactions.distinct.pluck(:reactable_type, :reactable_id)
      return [[], {}] if duplicate_reactables.empty?

      user_reactable_deltas = @delete_user.reactions
        .where(reactable_type: "User")
        .where.not(reactable_id: [@keep_user.id, @delete_user.id])
        .group(:reactable_id)
        .count

      @duplicate_reaction_reactables = duplicate_reactables
      @duplicate_reaction_refresh_ids = Reaction
        .where(user_id: @keep_user.id)
        .where(<<~SQL.squish, delete_user_id: @delete_user.id)
          EXISTS (
            SELECT 1
            FROM reactions AS dup
            WHERE dup.user_id = :delete_user_id
              AND dup.reactable_id = reactions.reactable_id
              AND dup.reactable_type = reactions.reactable_type
              AND dup.category = reactions.category
          )
        SQL
        .select("DISTINCT ON (reactions.reactable_type, reactions.reactable_id) reactions.id")
        .order(:reactable_type, :reactable_id, :id)
        .map(&:id)

      [duplicate_reactables, user_reactable_deltas]
    end

    def recalculate_reactable_reaction_counts(duplicate_reactables, user_reactable_deltas)
      public_categories = ReactionCategory.public.map(&:to_s)
      duplicate_reactables.group_by(&:first).each do |reactable_type, pairs|
        ids = pairs.map(&:last)
        case reactable_type
        when "Article"
          update_reactable_counts(Article, "Article", ids, public_categories)
        when "Comment"
          update_reactable_counts(Comment, "Comment", ids, public_categories)
        end
      end

      user_reactable_deltas.each do |user_id, delta|
        User.where(id: user_id).update_all(["reactions_count = GREATEST(reactions_count - ?, 0)", delta])
      end
    end

    def update_reactable_counts(klass, reactable_type, ids, public_categories)
      table = klass.table_name
      sql = <<~SQL.squish
        public_reactions_count = COALESCE(
          (SELECT COUNT(*) FROM reactions
           WHERE reactions.reactable_id = #{table}.id
             AND reactions.reactable_type = ?
             AND reactions.category IN (?)),
          0
        ),
        reactions_count = COALESCE(
          (SELECT COUNT(*) FROM reactions
           WHERE reactions.reactable_id = #{table}.id
             AND reactions.reactable_type = ?
             AND reactions.category NOT IN (?)),
          0
        )
      SQL

      ids.each_slice(500) do |batch_ids|
        klass.where(id: batch_ids).update_all(
          [sql, reactable_type, public_categories, reactable_type, public_categories],
        )
      end
    end

    def merge_comments
      deduplicate_conflicting_comments
      @delete_user.comments.update_all(user_id: @keep_user.id)
      @keep_user.update_column(:comments_count, @keep_user.comments.count)
      recalculate_commentable_comments_counts if @duplicate_comment_commentables.any?
    end

    def deduplicate_conflicting_comments
      loop do
        pair = next_conflicting_comment_pair
        break unless pair

        dup_comment, keep_comment_id, keep_ancestry = pair
        reparent_and_delete_duplicate_comment(dup_comment, keep_comment_id, keep_ancestry)
      end
    end

    def next_conflicting_comment_pair
      quoted_keep_user_id = ActiveRecord::Base.connection.quote(@keep_user.id)
      dup_comment = Comment
        .joins(<<~SQL.squish)
          INNER JOIN comments AS existing
            ON existing.user_id = #{quoted_keep_user_id}
           AND digest(existing.body_markdown, 'sha512'::text) = digest(comments.body_markdown, 'sha512'::text)
           AND existing.ancestry = comments.ancestry
           AND existing.commentable_id = comments.commentable_id
           AND existing.commentable_type = comments.commentable_type
        SQL
        .where(user_id: @delete_user.id)
        .select(
          "comments.id, comments.user_id, comments.ancestry, comments.commentable_type, " \
          "comments.commentable_id, comments.id_code, existing.id AS keep_comment_id, " \
          "existing.ancestry AS keep_ancestry",
        )
        .order(Arel.sql("LENGTH(comments.ancestry) ASC, comments.id ASC"))
        .first
      return unless dup_comment

      [dup_comment, dup_comment.keep_comment_id, dup_comment.keep_ancestry]
    end

    def reparent_and_delete_duplicate_comment(dup_comment, keep_comment_id, keep_ancestry)
      old_prefix = dup_comment.ancestry.present? ? "#{dup_comment.ancestry}/#{dup_comment.id}" : dup_comment.id.to_s
      new_prefix = keep_ancestry.present? ? "#{keep_ancestry}/#{keep_comment_id}" : keep_comment_id.to_s

      resolve_colliding_descendants(dup_comment, old_prefix, new_prefix)

      Comment.where(
        commentable_type: dup_comment.commentable_type,
        commentable_id: dup_comment.commentable_id,
      ).where(
        "ancestry = :old_prefix OR ancestry LIKE :old_like",
        old_prefix: old_prefix,
        old_like: "#{ActiveRecord::Base.sanitize_sql_like(old_prefix)}/%",
      ).update_all(
        ["ancestry = ? || substr(ancestry, ?)", new_prefix, old_prefix.length + 1],
      )

      record_duplicate_comment_cache_targets(dup_comment)
      delete_duplicate_comments([dup_comment.id])
    end

    def resolve_colliding_descendants(dup_comment, old_prefix, new_prefix)
      loop do
        colliding = next_colliding_descendant(dup_comment, old_prefix, new_prefix)
        break unless colliding

        reparent_and_delete_duplicate_comment(colliding, colliding.keep_comment_id, colliding.keep_ancestry)
      end
    end

    def next_colliding_descendant(dup_comment, old_prefix, new_prefix)
      quoted_new_prefix = ActiveRecord::Base.connection.quote(new_prefix)
      suffix_start = old_prefix.length + 1

      Comment
        .joins(<<~SQL.squish)
          INNER JOIN comments AS existing
            ON existing.user_id = comments.user_id
           AND digest(existing.body_markdown, 'sha512'::text) = digest(comments.body_markdown, 'sha512'::text)
           AND existing.commentable_id = comments.commentable_id
           AND existing.commentable_type = comments.commentable_type
           AND existing.ancestry = #{quoted_new_prefix} || substr(comments.ancestry, #{suffix_start})
        SQL
        .where(
          commentable_type: dup_comment.commentable_type,
          commentable_id: dup_comment.commentable_id,
        )
        .where(
          "comments.ancestry = :old_prefix OR comments.ancestry LIKE :old_like",
          old_prefix: old_prefix,
          old_like: "#{ActiveRecord::Base.sanitize_sql_like(old_prefix)}/%",
        )
        .select(
          "comments.id, comments.user_id, comments.ancestry, comments.commentable_type, " \
          "comments.commentable_id, comments.id_code, existing.id AS keep_comment_id, " \
          "existing.ancestry AS keep_ancestry",
        )
        .order(Arel.sql("LENGTH(comments.ancestry) ASC, comments.id ASC"))
        .first
    end

    def record_duplicate_comment_cache_targets(dup_comment)
      dup_comment.association(:user).target = @delete_user if dup_comment.user_id == @delete_user.id
      @duplicate_comment_keys << dup_comment.record_key
      @duplicate_comment_paths << dup_comment.path
      return unless dup_comment.commentable_id

      @duplicate_comment_commentables << [dup_comment.commentable_type, dup_comment.commentable_id]
    end

    def delete_duplicate_comments(dup_ids)
      Notification.remove_all_without_delay(notifiable_ids: dup_ids, notifiable_type: "Comment")
      mention_ids = Mention.where(mentionable_type: "Comment", mentionable_id: dup_ids).ids
      Notification.remove_all_without_delay(notifiable_ids: mention_ids, notifiable_type: "Mention") if mention_ids.any?

      author_deltas = Comment.where(id: dup_ids)
        .where.not(user_id: [@delete_user.id, @keep_user.id])
        .group(:user_id)
        .count
      reactor_deltas = Reaction.where(reactable_type: "Comment", reactable_id: dup_ids)
        .where.not(user_id: @delete_user.id)
        .group(:user_id)
        .count
      Reaction.where(reactable_type: "Comment", reactable_id: dup_ids).delete_all
      Mention.where(id: mention_ids).delete_all if mention_ids.any?
      NotificationSubscription.where(notifiable_type: "Comment", notifiable_id: dup_ids).delete_all
      ConceptMembership.where(record_type: "Comment", record_id: dup_ids).delete_all
      AiAudit.where(affected_content_type: "Comment", affected_content_id: dup_ids)
        .update_all(affected_content_type: nil, affected_content_id: nil)
      Comment.where(id: dup_ids).delete_all
      decrement_user_reactions_counts(reactor_deltas) if reactor_deltas.any?
      decrement_user_comments_counts(author_deltas) if author_deltas.any?
    end

    def decrement_user_reactions_counts(reactor_deltas)
      reactor_deltas.each do |user_id, delta|
        User.where(id: user_id).update_all(["reactions_count = GREATEST(reactions_count - ?, 0)", delta])
      end
    end

    def decrement_user_comments_counts(author_deltas)
      author_deltas.each do |user_id, delta|
        User.where(id: user_id).update_all(["comments_count = GREATEST(comments_count - ?, 0)", delta])
      end
    end

    def recalculate_commentable_comments_counts
      @duplicate_comment_commentables.group_by(&:first).each do |commentable_type, pairs|
        next unless Comment::COMMENTABLE_TYPES.include?(commentable_type)

        klass = commentable_type.constantize
        table = klass.table_name
        ids = pairs.map(&:last)
        extra_assignment = commentable_type == "Article" ? ", displayed_comments_count = NULL" : ""

        sql = <<~SQL.squish
          comments_count = COALESCE(
            (SELECT COUNT(*) FROM comments
             WHERE comments.commentable_id = #{table}.id
               AND comments.commentable_type = ?
               AND comments.deleted IS NOT TRUE),
            0
          )#{extra_assignment}
        SQL

        ids.each_slice(500) do |batch_ids|
          klass.where(id: batch_ids).update_all([sql, commentable_type])
        end
      end
    end

    def refresh_deduplicated_caches
      @duplicate_reaction_reactables.each do |reactable_type, reactable_id|
        Rails.cache.delete("reaction_counts_for_reactable-#{reactable_type}-#{reactable_id}")
        Rails.cache.delete("count_for_reactable-Article-#{reactable_id}") if reactable_type == "Article"
      end

      @duplicate_reaction_refresh_ids.each do |reaction_id|
        Reactions::BustReactableCacheWorker.perform_async(reaction_id)
        Reactions::UpdateRelevantScoresWorker.perform_async(reaction_id)
      end

      delay = BustCacheBaseWorker::AFTER_COMMIT_DELAY
      if @merged_article_notice_keys.any?
        EdgeCache::PurgeByKeyWorker.perform_in(delay, @merged_article_notice_keys, @merged_article_notice_paths)
      end

      return if @duplicate_comment_keys.empty?

      EdgeCache::PurgeByKeyWorker.perform_in(delay, @duplicate_comment_keys, @duplicate_comment_paths)
      @duplicate_comment_commentables.each do |commentable_type, commentable_id|
        Comments::BustCommentableCacheWorker.perform_in(delay, commentable_type, commentable_id)
      end
    end

    def merge_articles
      resolve_conflicting_article_slugs
      @delete_user.articles.update_all(user_id: @keep_user.id)
      @keep_user.update_column(:articles_count, @keep_user.articles.count)
    end

    def merge_article_notices
      affected_article_ids = @delete_user.article_notices.distinct.pluck(:article_id)
      Article.where(id: affected_article_ids).select(:id, :path).find_each do |article|
        @merged_article_notice_keys << article.record_key
        @merged_article_notice_paths << article.path
        @merged_article_notice_paths << "#{article.path}/comments"
      end
      @delete_user.article_notices.update_all(owner_id: @keep_user.id)
    end

    def resolve_conflicting_article_slugs
      conflicting = @delete_user.articles
        .where.not(slug: nil)
        .where(slug: @keep_user.articles.where.not(slug: nil).select(:slug))
        .select(:id, :slug)
        .to_a
      return if conflicting.empty?

      taken_slugs = Article.where(user_id: [@keep_user.id, @delete_user.id])
        .where.not(slug: nil)
        .pluck(:slug)
        .to_set

      conflicting.each do |article|
        candidate = unique_merged_slug(article, taken_slugs)
        taken_slugs.add(candidate)
        article.update_column(:slug, candidate)
      end
    end

    def unique_merged_slug(article, taken_slugs)
      base = article.slug.presence || "article"
      candidate = "#{base}-#{article.id}"
      suffix = 1
      while taken_slugs.include?(candidate)
        candidate = "#{base}-#{article.id}-#{suffix}"
        suffix += 1
      end
      candidate
    end
  end
end
