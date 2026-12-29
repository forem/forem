class OrganizationPolicy < ApplicationPolicy
  def article_analytics?
    part_of_org? && FeatureFlag.enabled?(:org_article_analytics, FeatureFlag::Actor[record])
  end

  def create?
    !user.spam_or_suspended?
  end

  def update?
    !user.spam_or_suspended? && (user.any_admin? || user.org_admin?(record))
  end

  def destroy?
    user.super_admin? || (user.org_admin?(record) && record.destroyable?)
  end

  def admin_delete?
    user.super_admin?
  end

  def leave_org?
    part_of_org?
  end

  def part_of_org?
    return false if record.blank?

    user.org_member?(record)
  end

  def admin_of_org?
    return false if record.blank?

    user.org_admin?(record)
  end

  alias generate_new_secret? update?

  # The analytics? policy method is also on the UserPolicy.  This exists specifically to allow for
  # "duck-typing" on the tests.
  def analytics?
    user.super_admin? || part_of_org?
  end

  def article_reactions?
    (user.super_admin? || admin_of_org?) &&
      FeatureFlag.enabled?(:org_article_reactions, FeatureFlag::Actor[record])
  end

  def related_articles?
    part_of_org? && FeatureFlag.enabled?(:org_related_articles, FeatureFlag::Actor[record])
  end
end
