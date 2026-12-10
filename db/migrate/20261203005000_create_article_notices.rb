class CreateArticleNotices < ActiveRecord::Migration[8.0]
  def change
    create_table :article_notices do |t|
      t.references :article, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :owner, polymorphic: true, null: true, index: true
      t.text :body_markdown, null: false
      t.text :processed_html, null: false
      t.string :placement, null: false
      t.timestamps
    end

    add_index :article_notices, %i[article_id placement],
              name: "index_article_notices_on_article_id_and_placement"
    add_check_constraint :article_notices,
                         "(owner_type IS NULL AND owner_id IS NULL) OR " \
                         "(owner_type IN ('Organization', 'User') AND owner_id IS NOT NULL)",
                         name: "check_article_notices_owner_consistency"
  end
end
