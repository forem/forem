class FlagAppealPolicy < ApplicationPolicy
  def index?
    read?
  end

  def show?
    read?
  end

  def reject?
    return false unless active_user?

    user.sub_permission?(resource: FlagAppeal, clause: :reject)
  end

  def approve?
    return false unless active_user?

    user.sub_permission?(resource: FlagAppeal, clause: :approve)
  end

  def unrestricted?
    read?
  end

  private

  def read?
    return false unless active_user?

    user.any_admin? || SubPermissions.unrestricted_grant?(user: user, resource: FlagAppeal)
  end

  def active_user?
    user.present? && !user.spam_or_suspended?
  end
end
