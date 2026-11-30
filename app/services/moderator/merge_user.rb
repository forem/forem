module Moderator
  class MergeUser < ManageActivityAndRoles
    def self.call(admin:, keep_user:, delete_user_id:)
      new(keep_user: keep_user, admin: admin, delete_user_id: delete_user_id).merge
    end

    attr_reader :keep_user, :admin, :delete_user_id

    def initialize(admin:, keep_user:, delete_user_id:)
      @keep_user = keep_user
      @admin = admin
      @delete_user = User.find(delete_user_id.to_i)
    end

    def merge
      raise StandardError, I18n.t("services.moderator.merge_user.same_user") if @delete_user.id == @keep_user.id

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

      EdgeCache::BustUser.call(@keep_user)
    end

    private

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
      raise StandardError, I18n.t("services.moderator.merge_user.multiple") if @delete_user.identities.count >= 2
      raise StandardError, I18n.t("services.moderator.merge_user.duplicate") if
        (@delete_user.identities.pluck(:provider) & @keep_user.identities.pluck(:provider)).any?

      return true if @delete_user.identities.none?

      @delete_user.identities.update_all(user_id: @keep_user.id)
    end

    def update_social
      old_tu = @delete_user.twitter_username
      old_gu = @delete_user.github_username
      @delete_user.update_columns(twitter_username: nil, github_username: nil)
      @keep_user.update_columns(twitter_username: old_tu) if @keep_user.twitter_username.nil? && old_tu.present?
      @keep_user.update_columns(github_username: old_gu) if @keep_user.github_username.nil? && old_gu.present?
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
      delete_user_followers.delete_all
      true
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
      merge_reactions if @delete_user.reactions.exists?
      merge_comments if @delete_user.comments.exists?
      merge_articles if @delete_user.articles.exists?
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
      @delete_user.reactions.delete_all
      @keep_user.update_column(:reactions_count, @keep_user.reactions.count)
    end

    def merge_comments
      @delete_user.comments
        .where(<<~SQL.squish, keep_user_id: @keep_user.id)
          NOT EXISTS (
            SELECT 1
            FROM comments AS existing
            WHERE existing.user_id = :keep_user_id
              AND digest(existing.body_markdown, 'sha512'::text) = digest(comments.body_markdown, 'sha512'::text)
              AND existing.ancestry = comments.ancestry
              AND existing.commentable_id = comments.commentable_id
              AND existing.commentable_type = comments.commentable_type
          )
        SQL
        .update_all(user_id: @keep_user.id)
      @keep_user.update_column(:comments_count, @keep_user.comments.count)
    end

    def merge_articles
      resolve_conflicting_article_slugs
      @delete_user.articles.update_all(user_id: @keep_user.id)
      @keep_user.update_column(:articles_count, @keep_user.articles.count)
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
