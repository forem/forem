class CreateArticleOrganizationReferences < ActiveRecord::Migration[8.0]
  def change
    create_table :article_organization_references do |t|
      t.references :article, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :organization, null: false, foreign_key: { on_delete: :cascade }
      t.integer :source, null: false, default: 0

      t.timestamps
    end

    add_index :article_organization_references, %i[article_id organization_id source],
              unique: true, name: "index_article_org_refs_on_article_org_and_source"
  end
end
