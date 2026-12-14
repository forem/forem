class ArticleNoticePolicy < ApplicationPolicy
  def initialize(user, record)
    @user = user
    @record = record
  end

  def index?
    published_article?
  end

  def show?
    published_article?
  end

  def create?
    site_admin? && published_article? && record.site_owned?
  end

  def update?
    site_admin? && published_article? && record.site_owned?
  end

  def destroy?
    site_admin? && record.site_owned?
  end

  def manage_as_organization?
    destroy_as_organization? && published_article?
  end

  def destroy_as_organization?
    return false unless user.present? && !user.spam_or_suspended?
    return false unless record.organization_owned? && record.owner_id.present?

    record.owner_id == record.article&.organization_id && user.org_admin?(record.owner_id)
  end

  private

  def site_admin?
    user.present? && user.any_admin? && !user.spam_or_suspended?
  end

  def published_article?
    article = record.article
    article.present? && article.published? && article.published_at? && !article.scheduled?
  end
end
