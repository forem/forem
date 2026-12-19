class UserModerationPolicy < ApplicationPolicy
  def mark_spam?
    return false unless active_user?

    elevated_user? || user.sub_permission?(resource: UserModeration, clause: :mark_spam)
  end

  def unrestricted?
    return false unless active_user?

    elevated_user? || SubPermissions.unrestricted_grant?(user: user, resource: UserModeration)
  end

  def elevated?
    active_user? && elevated_user?
  end

  private

  def elevated_user?
    user.any_admin? || user.super_moderator?
  end

  def active_user?
    user.present? && !user.spam_or_suspended?
  end
end
