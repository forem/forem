class GenerateArticleEmbeddingWorker
  include Sidekiq::Job
  sidekiq_options queue: :low_priority, lock: :until_executing, on_conflict: :replace

  # Lightweight representation: Title, Tags, and first 1000 characters of the body
  def self.embedding_text(article)
    <<~TEXT
      Title: #{article.title}
      Tags: #{article.cached_tag_list}
      Summary: #{article.body_markdown.truncate(1000)}
    TEXT
  end

  def perform(article_id)
    article = Article.find_by(id: article_id)
    return unless article && article.published? && article.respond_to?(:semantic_embedding)

    client = Ai::Embedding.new(affected_content: article, wrapper: self)
    embedding = client.call(self.class.embedding_text(article), task_type: "RETRIEVAL_DOCUMENT",
                                                                output_dimensionality: 768)

    if embedding
      article.update_column(:semantic_embedding, embedding)
      UpdateUserInterestEmbeddingWorker.perform_async(article.user_id, article.id)
      Concepts::ClassifyRecordWorker.perform_async("Article", article.id)
    end
  end
end
