class CreateProfileDrafts < ActiveRecord::Migration[8.0]
  def change
    create_table :profile_drafts do |t|
      t.references :user, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.references :article, foreign_key: { on_delete: :nullify }
      t.string :theme, null: false, default: "scrapbook"
      t.string :milestone
      t.text :story
      t.string :stickers, array: true, null: false, default: []
      t.string :sections, array: true, null: false, default: %w[lid first article]
      t.timestamps
    end
  end
end
