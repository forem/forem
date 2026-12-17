# Unrestricted grants can manage pages for organizations with org_readme enabled.
# The page management endpoint checks each submitted field against its grant.
# NOTE: It is not backed by a database table and should not be expected to function like a
# traditional Rails model.
class OrganizationPageManagement < ApplicationRecord
  resourcify
end
