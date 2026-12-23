class CreateAgentPageReads < ActiveRecord::Migration[8.0]
  def change
    create_table :agent_page_reads do |t|
      t.references :article, null: true, foreign_key: { on_delete: :cascade }, index: false
      t.string :path, null: false
      t.string :page_type, null: false
      t.string :content_format, null: false
      t.string :agent
      t.string :agent_type, null: false
      t.string :user_agent
      t.integer :counts_for, null: false, default: 1
      t.datetime :created_at, null: false

      t.index %i[article_id created_at]
      t.index :created_at
    end
  end
end
