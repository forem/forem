namespace :embeddings do
  desc "Re-embed every stored article and comment vector with the current model, in SHARDS job chains per type"
  task :reembed, [:shards] => :environment do |_task, args|
    shards = (args[:shards] || 8).to_i
    %w[Article Comment].each do |record_type|
      shards.times { |shard| Embeddings::ReembedWorker.perform_async(record_type, shard, shards) }
    end
    puts "Enqueued #{shards} chains each for articles and comments"
  end

  desc "Re-embed concept anchors and rebuild concept memberships (run after embeddings:reembed finishes)"
  task reanchor_concepts: :environment do
    Concept.find_each do |concept|
      Concepts::AnchorGenerator.new(concept).call
      concept.save!
      Concepts::BackfillClassifierWorker.perform_async(concept.id)
    end
  end
end
