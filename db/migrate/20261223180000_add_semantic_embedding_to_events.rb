class AddSemanticEmbeddingToEvents < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def up
    add_column :events, :semantic_embedding, :vector, limit: 768, if_not_exists: true
    add_index :events, :semantic_embedding, using: :hnsw, opclass: :vector_cosine_ops, algorithm: :concurrently
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
