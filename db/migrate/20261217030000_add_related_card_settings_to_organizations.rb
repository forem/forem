class AddRelatedCardSettingsToOrganizations < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  # rubocop:disable Rails/BulkChangeTable
  def up
    add_column :organizations, :related_tag_names, :string, array: true, default: [], null: false, if_not_exists: true
    add_column :organizations, :related_cards_hidden, :boolean, default: false, null: false, if_not_exists: true
    add_index :organizations, :related_tag_names, using: :gin, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :organizations, :related_tag_names, algorithm: :concurrently, if_exists: true
    safety_assured do
      remove_column :organizations, :related_tag_names, if_exists: true
      remove_column :organizations, :related_cards_hidden, if_exists: true
    end
  end
  # rubocop:enable Rails/BulkChangeTable
end
