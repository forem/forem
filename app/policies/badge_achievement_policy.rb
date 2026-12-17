class BadgeAchievementPolicy < ApplicationPolicy
  def api?
    read?
  end

  def index?
    read?
  end

  def show?
    read?
  end

  def award?
    return false unless active_user?

    user.sub_permission?(resource: BadgeAchievement, clause: :award)
  end

  def revoke?
    return false unless active_user?

    user.sub_permission?(resource: BadgeAchievement, clause: :revoke)
  end

  def unrestricted?
    read?
  end

  private

  def read?
    return false unless active_user?

    user.any_admin? || SubPermissions.unrestricted_grant?(user: user, resource: BadgeAchievement)
  end

  def active_user?
    user.present? && !user.spam_or_suspended?
  end
end
