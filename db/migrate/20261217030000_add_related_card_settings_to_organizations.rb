class AddRelatedCardSettingsToOrganizations < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def change
    change_table :organizations, bulk: true do |t|
      t.string :related_tag_names, array: true, default: [], null: false
      t.boolean :related_cards_hidden, default: false, null: false
    end
    add_index :organizations, :related_tag_names, using: :gin, algorithm: :concurrently
  end
end
