class CreateOrganizationArticleNotices < ActiveRecord::Migration[8.0]
  def change
    create_table :organization_article_notices do |t|
      t.references :article, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :organization, null: false, foreign_key: { on_delete: :cascade }
      t.string :message, limit: 300, null: false
      t.string :placement, null: false
      t.text :link_url
      t.timestamps
      t.index %i[article_id organization_id], unique: true
    end
  end
end
