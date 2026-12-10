module Embeddings
  # Re-embeds every stored article or comment vector with the current embedding model, so vectors made
  # by an earlier provider or model don't share an index with new ones. Started by `rake embeddings:reembed`:
  # each chain owns the ids where id % shards == shard and re-enqueues itself after each batch.
  # Skips the interest and concept side effects of the per-record workers; `rake embeddings:reanchor_concepts`
  # rebuilds concepts once the chains finish.
  class ReembedWorker
    include Sidekiq::Job
    sidekiq_options queue: :low_priority, retry: 5

    BATCH_SIZE = 50
    COLUMNS = { "Article" => %i[id title cached_tag_list body_markdown], "Comment" => %i[id body_markdown] }.freeze

    def perform(record_type, shard, shards, after_id = 0)
      klass = record_type.constantize
      records = klass.select(*COLUMNS.fetch(record_type))
        .where.not(semantic_embedding: nil)
        .where("#{klass.table_name}.id > ? AND #{klass.table_name}.id % ? = ?", after_id, shards, shard)
        .order(:id).limit(BATCH_SIZE).to_a

      records.each do |record|
        text = record.is_a?(Article) ? GenerateArticleEmbeddingWorker.embedding_text(record) : record.body_markdown
        next if text.blank?

        embedding = Ai::Embedding.new(affected_content: record, wrapper: self)
          .call(text, task_type: "RETRIEVAL_DOCUMENT", output_dimensionality: 768)
        record.update_column(:semantic_embedding, embedding)
      end

      self.class.perform_async(record_type, shard, shards, records.last.id) if records.size == BATCH_SIZE
    end
  end
end
