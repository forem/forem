class CommentPolicy < ApplicationPolicy
  def self.limit_comment_creation_to_admins?(subforem_id: nil)
    Settings::General.limit_comment_creation_to_admins(subforem_id: subforem_id)
  end

  # @param query [Symbol]
  def self.include_hidden_dom_class_for?(query:)
    case query.to_sym
    when :create?, :new?, :create, :new
      limit_comment_creation_to_admins?
    else
      false
    end
  end

  def edit?
    return false if user.spam_or_suspended?

    user_author?
  end

  def destroy?
    user_author?
  end

  def create?
    return false if user.spam_or_suspended? || user.comment_suspended?
    return true unless comment_creation_limited_to_admins?

    user_any_admin?
  end

  alias new? create?

  alias update? edit?

  alias delete_confirm? destroy?

  alias settings? edit?

  def preview?
    true
  end

  def subscribe?
    !user.spam_or_suspended?
  end

  def unsubscribe?
    true
  end

  def moderate?
    return false if user.spam_or_suspended?
    return true if user.trusted?

    Authorizer.for(user: user).accesses_mod_response_templates?
  end

  def moderator_create?
    return false if user.spam_or_suspended? || user.comment_suspended?
    return user_any_admin? if comment_creation_limited_to_admins?

    Authorizer.for(user: user).accesses_mod_response_templates?
  end

  def hide?
    user_commentable_author? && !record.by_staff_account?
  end

  alias unhide? hide?

  def admin_delete?
    user_any_admin?
  end

  # Support staff need to reach a comment's admin page in order to recover
  # comments that community downvotes or flags have pushed below the hide
  # threshold, so they're granted the same read access as any admin.
  def admin_access?
    user_any_admin? || support_admin?
  end

  def permitted_attributes_for_update
    %i[body_markdown receive_notifications ai_disclosure_level]
  end

  def permitted_attributes_for_preview
    %i[body_markdown]
  end

  def permitted_attributes_for_subscribe
    %i[subscription_id comment_id article_id]
  end

  def permitted_attributes_for_unsubscribe
    %i[subscription_id]
  end

  def permitted_attributes_for_create
    %i[body_markdown commentable_id commentable_type parent_id ai_disclosure_level]
  end

  def permitted_attributes_for_moderator_create
    %i[commentable_id commentable_type parent_id]
  end

  private

  def user_moderator?
    user.moderator_for_tags.present?
  end

  def user_author?
    return false unless record.respond_to?(:user_id)

    record.user_id == user.id
  end

  def user_commentable_author?
    record.commentable.present? && record.commentable.user_id == user.id
  end

  def comment_creation_limited_to_admins?
    return true if self.class.limit_comment_creation_to_admins?

    target_subforem_id = target_commentable_subforem_id
    return false unless target_subforem_id && target_subforem_id != RequestStore.store[:subforem_id]

    self.class.limit_comment_creation_to_admins?(subforem_id: target_subforem_id)
  end

  def target_commentable_subforem_id
    return unless record.is_a?(Comment)

    commentable = record.commentable
    commentable.subforem_id if commentable.respond_to?(:subforem_id)
  end
end
