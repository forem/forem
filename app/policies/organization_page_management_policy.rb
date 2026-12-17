class OrganizationPageManagementPolicy < ApplicationPolicy
  # The record contains every submitted field, including fields with unchanged values.
  def update?
    clauses = record.map { |field| SubPermissions::PAGE_MANAGEMENT_FIELDS[field] }
    return false if clauses.empty? || clauses.include?(nil)
    return true if user.super_admin?

    SubPermissions.grants_allow?(user: user, resource: OrganizationPageManagement, clauses: clauses)
  end
end
