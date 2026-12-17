class FeedbackMessagePolicy < ApplicationPolicy
  def read?
    return false unless active_user?

    user.any_admin? || SubPermissions.unrestricted_grant?(user: user, resource: FeedbackMessage)
  end

  def resolve?
    return false unless active_user?

    user.sub_permission?(resource: FeedbackMessage, clause: :resolve)
  end

  def unrestricted?
    read?
  end

  private

  def active_user?
    user.present? && !user.spam_or_suspended?
  end
end
