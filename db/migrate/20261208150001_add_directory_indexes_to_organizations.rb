class AddDirectoryIndexesToOrganizations < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def change
    add_index :organizations, :directory_categories, using: :gin, algorithm: :concurrently
    add_index :organizations, "directory_priority DESC, LOWER(name), id",
              name: :index_organizations_on_directory_order, algorithm: :concurrently
  end
end
