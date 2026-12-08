class AddDirectoryFieldsToOrganizations < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def change
    add_column :organizations, :directory_intro, :string, limit: 160
    add_column :organizations, :directory_categories, :string, array: true, default: [], null: false
    add_column :organizations, :directory_featured, :boolean, default: nil, null: true
    add_column :organizations, :directory_priority, :integer, default: 0, null: false

    add_index :organizations, :directory_categories, using: :gin, algorithm: :concurrently
    add_index :organizations, "directory_priority DESC, LOWER(name), id",
              name: :index_organizations_on_directory_order, algorithm: :concurrently
  end
end
