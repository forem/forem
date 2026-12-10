require "rails_helper"

RSpec.describe Embeddings::ReembedWorker, type: :worker do
  let(:client) { instance_double(Ai::Embedding, call: Array.new(768, 0.2)) }

  before do
    allow(Ai::Embedding).to receive(:new).and_return(client)
    allow(described_class).to receive(:perform_async)
  end

  it "re-embeds only the stored vectors in its shard, without the per-record side effects" do
    embedded = create_list(:article, 2).each { |a| a.update_column(:semantic_embedding, Array.new(768, 0.1)) }
    unembedded = create(:article)
    allow(UpdateUserInterestEmbeddingWorker).to receive(:perform_async)

    described_class.new.perform("Article", 0, 1)

    expect(embedded.map { |a| a.reload.semantic_embedding }).to all(eq(Array.new(768, 0.2)))
    expect(unembedded.reload.semantic_embedding).to be_nil
    expect(client).to have_received(:call)
      .with(GenerateArticleEmbeddingWorker.embedding_text(embedded.first), task_type: "RETRIEVAL_DOCUMENT",
                                                                           output_dimensionality: 768)
    expect(UpdateUserInterestEmbeddingWorker).not_to have_received(:perform_async)
    expect(described_class).not_to have_received(:perform_async)
  end

  it "skips ids outside its shard" do
    article = create(:article)
    article.update_column(:semantic_embedding, Array.new(768, 0.1))

    described_class.new.perform("Article", (article.id + 1) % 2, 2)

    expect(article.reload.semantic_embedding).to eq(Array.new(768, 0.1))
  end

  it "re-enqueues itself after a full batch" do
    stub_const("#{described_class}::BATCH_SIZE", 1)
    comments = create_list(:comment, 2).each { |c| c.update_column(:semantic_embedding, Array.new(768, 0.1)) }

    described_class.new.perform("Comment", 0, 1)

    expect(comments.first.reload.semantic_embedding).to eq(Array.new(768, 0.2))
    expect(comments.last.reload.semantic_embedding).to eq(Array.new(768, 0.1))
    expect(described_class).to have_received(:perform_async).with("Comment", 0, 1, comments.first.id)
  end
end
