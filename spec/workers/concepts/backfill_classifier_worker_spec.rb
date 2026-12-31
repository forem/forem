require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Concepts::BackfillClassifierWorker, type: :worker do
  before_all { RequestStore.clear! }

  let_it_be(:embedding1) { Array.new(768, 0.1) }
  let_it_be(:embedding2) { Array.new(768) { |i| i.even? ? 0.1 : -0.1 } } # orthogonal to embedding1
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:concept, refind: true) { create(:concept, anchor_embedding: embedding1) }

  # We use update_column here to bypass any potential validation issues during setup
  let_it_be(:article_matching) do
    art = create(:article, user: author, published: true, with_tags: false, with_main_image: false)
    art.update_column(:semantic_embedding, embedding1)
    art
  end

  let_it_be(:article_far) do
    art = create(:article, user: author, published: true, with_tags: false, with_main_image: false)
    art.update_column(:semantic_embedding, embedding2)
    art
  end

  let_it_be(:comment_matching) do
    com = create(:comment, user: author, commentable: article_matching)
    com.update_column(:semantic_embedding, embedding1)
    com
  end

  let_it_be(:comment_far) do
    com = create(:comment, user: author, commentable: article_far)
    com.update_column(:semantic_embedding, embedding2)
    com
  end

  it "retroactively creates memberships for matching published articles and comments" do
    expect do
      described_class.new.perform(concept.id)
    end.to change(ConceptMembership, :count).by(2)

    expect(concept.articles).to contain_exactly(article_matching)
    expect(concept.comments).to contain_exactly(comment_matching)
  end

  it "cleans up existing memberships before running backfill" do
    create(:concept_membership, concept: concept, record: article_matching, distance: 0.1)
    create(:concept_membership, concept: concept, record: article_far, distance: 0.9) # stale membership
    create(:concept_membership, concept: concept, record: comment_matching, distance: 0.1)

    expect do
      described_class.new.perform(concept.id)
    end.to change(ConceptMembership, :count).by(-1) # Deletes 3, inserts 2 => net change -1

    expect(concept.articles).to contain_exactly(article_matching)
    expect(concept.comments).to contain_exactly(comment_matching)
  end
end
