class OrganizationDirectoryPolicy < ApplicationPolicy
  # The record contains every submitted field, including fields with unchanged values.
  def update?
    clauses = record.map { |field| SubPermissions::DIRECTORY_FIELDS[field] }
    return false if clauses.empty? || clauses.include?(nil)
    return true if user.super_admin?

    SubPermissions.grants_allow?(user: user, resource: OrganizationDirectory, clauses: clauses)
  end
end
