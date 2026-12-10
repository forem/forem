#  @note When we destroy the related user, it's using dependent:
#        :delete for the relationship.  That means no before/after
#        destroy callbacks will be called on this object.
#
# @note When we destroy the related article, it's using dependent:
#       :delete for the relationship.  That means no before/after
#       destroy callbacks will be called on this object.
class NotificationSubscription < ApplicationRecord
  ALLOWED_NOTIFIABLE_TYPES = %w[Comment Article].freeze

  belongs_to :notifiable, polymorphic: true
  belongs_to :user

  validates :config, presence: true, inclusion: { in: %w[all_comments top_level_comments only_author_comments] }
  validates :notifiable_type, presence: true, inclusion: { in: ALLOWED_NOTIFIABLE_TYPES }
  validates :user_id, uniqueness: { scope: %i[notifiable_type notifiable_id] }

  def self.for_notifiable(notifiable = nil, notifiable_type: nil, notifiable_id: nil)
    notifiable_type ||= notifiable&.class&.polymorphic_name
    notifiable_id ||= notifiable&.id

    return none if !notifiable_type || !notifiable_id

    where(notifiable_type: notifiable_type, notifiable_id: notifiable_id)
  end

  class << self
    def normalize_notifiable_type(notifiable_type)
      normalized = notifiable_type.to_s.capitalize
      normalized if ALLOWED_NOTIFIABLE_TYPES.include?(normalized)
    end

    # Resolves a subscribable Article or Comment that is visible to the given user.
    def find_visible_notifiable!(user, notifiable_type:, notifiable_id:)
      normalized_type = normalize_notifiable_type(notifiable_type)
      raise ActiveRecord::RecordNotFound unless normalized_type

      record = case normalized_type
               when "Article"
                 Article.includes(:user).find(notifiable_id)
               when "Comment"
                 Comment.includes(:commentable).find(notifiable_id)
               end

      raise ActiveRecord::RecordNotFound unless notifiable_visible_to?(record, user)

      record
    end

    def notifiable_visible_to?(record, user, org_admin_ids: nil)
      case record
      when Article
        article_visible_to?(record, user, org_admin_ids: org_admin_ids)
      when Comment
        comment_visible_to?(record, user, org_admin_ids: org_admin_ids)
      else
        false
      end
    end

    # Filters candidate recipient IDs down to users who can currently view the record,
    # short-circuiting with no recipient queries when the record is publicly visible.
    def visible_recipient_ids(record, user_ids, publicly_visible: nil)
      ids = Array(user_ids)
      return [] if ids.empty?

      is_public = publicly_visible.nil? ? notifiable_visible_to?(record, nil) : publicly_visible
      return ids if is_public

      article = record.is_a?(Comment) ? record.commentable : record
      preload_article_author_roles(article)
      org_admin_ids = organization_admin_ids_for(article, ids)

      User.where(id: ids).includes(:roles).filter_map do |recipient|
        recipient.id if notifiable_visible_to?(record, recipient, org_admin_ids: org_admin_ids)
      end
    end

    # @param notifiable [Comment, Article]
    #
    # @see notifiable_type's validation
    def update_notification_subscriptions(notifiable)
      NotificationSubscriptions::UpdateWorker.perform_async(
        notifiable.id,
        notifiable.class.name,
      )
    end

    private

    def preload_article_author_roles(article)
      return unless article.is_a?(Article) && article.user
      return if article.user.association(:roles).loaded?

      ActiveRecord::Associations::Preloader.new(records: [article.user], associations: :roles).call
    end

    def organization_admin_ids_for(article, user_ids)
      return unless article.is_a?(Article) && article.organization_id.present?
      return if article.user.nil? || article.user.spam?
      return if article.published? && !article.scheduled?

      OrganizationMembership.admin
        .where(organization_id: article.organization_id, user_id: user_ids)
        .pluck(:user_id)
        .to_set
    end

    def article_visible_to?(article, user, org_admin_ids: nil)
      return false unless article.user
      return user&.any_admin? == true if article.user.spam?
      return true if article.published? && !article.scheduled?

      article_collaborator?(article, user, org_admin_ids: org_admin_ids)
    end

    def article_collaborator?(article, user, org_admin_ids: nil)
      return false unless user
      return true if user.any_admin? || article.user_id == user.id || Array(article.co_author_ids).include?(user.id)
      return false if article.organization_id.blank?
      return org_admin_ids.include?(user.id) if org_admin_ids

      user.org_admin?(article.organization_id)
    end

    def comment_visible_to?(comment, user, org_admin_ids: nil)
      return true if user&.any_admin?
      return true if user && comment.user_id == user.id
      return false if comment_hidden_from_readers?(comment)

      commentable_visible_to?(comment.commentable, user, org_admin_ids: org_admin_ids)
    end

    def comment_hidden_from_readers?(comment)
      comment.deleted? ||
        comment.hidden_by_commentable_user? ||
        (comment.score.to_i < Comment::HIDE_THRESHOLD && !comment.has_children?)
    end

    def commentable_visible_to?(commentable, user, org_admin_ids: nil)
      case commentable
      when Article
        article_visible_to?(commentable, user, org_admin_ids: org_admin_ids)
      when PodcastEpisode
        commentable.reachable? && commentable.podcast&.published? == true
      else
        false
      end
    end
  end
end
