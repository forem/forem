class CreateArticleNotices < ActiveRecord::Migration[8.0]
  def change
    create_table :article_notices do |t|
      t.references :article, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.string :message, limit: 300, null: false
      t.string :placement, null: false
      t.text :link_url
      t.timestamps
    end
  end
end
