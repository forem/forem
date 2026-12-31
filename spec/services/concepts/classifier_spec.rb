require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Concepts::Classifier do
  before_all { RequestStore.clear! }

  let_it_be(:embedding1) { Array.new(768, 0.1) }
  let_it_be(:embedding2) { Array.new(768) { |i| i < 118 ? 0.0 : 0.1 } }
  let_it_be(:embedding3) { Array.new(768) { |i| i.even? ? 0.1 : -0.1 } } # orthogonal/far away

  let_it_be(:concept1, refind: true) { create(:concept, anchor_embedding: embedding1) }
  let_it_be(:concept2, refind: true) { create(:concept, anchor_embedding: embedding2) }
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false, semantic_embedding: embedding1)
  end
  let_it_be(:comment, refind: true) do
    create(:comment, user: author, commentable: article, semantic_embedding: embedding1)
  end

  describe "#call" do
    context "with an article" do
      it "creates concept memberships for matching concepts" do
        classifier = described_class.new(article)

        expect do
          classifier.call(threshold: 0.14)
        end.to change(ConceptMembership, :count).by(2)

        expect(article.concepts).to contain_exactly(concept1, concept2)
      end

      it "removes concept memberships that no longer qualify" do
        create(:concept_membership, concept: concept1, record: article, distance: 0.0)
        create(:concept_membership, concept: concept2, record: article, distance: 0.05)

        # Update embedding to be far away
        article.update_column(:semantic_embedding, embedding3)
        article.reload
        classifier = described_class.new(article)

        expect do
          classifier.call(threshold: 0.14)
        end.to change(ConceptMembership, :count).by(-2)

        expect(article.concepts).to be_empty
      end

      it "updates the distance of existing memberships without duplicating them" do
        membership = create(:concept_membership, concept: concept1, record: article, distance: 0.5)
        classifier = described_class.new(article)

        expect do
          classifier.call(threshold: 0.14)
        end.to change(ConceptMembership, :count).by(1)

        expect(membership.reload.distance).to be_within(0.0001).of(0.0)
        expect(article.concepts).to contain_exactly(concept1, concept2)
      end
    end

    context "with a comment" do
      it "creates concept memberships for matching concepts" do
        classifier = described_class.new(comment)

        expect do
          classifier.call(threshold: 0.14)
        end.to change(ConceptMembership, :count).by(2)

        expect(comment.concepts).to contain_exactly(concept1, concept2)
      end

      it "removes concept memberships that no longer qualify" do
        create(:concept_membership, concept: concept1, record: comment, distance: 0.0)
        create(:concept_membership, concept: concept2, record: comment, distance: 0.05)

        # Update embedding to be far away
        comment.update_column(:semantic_embedding, embedding3)
        comment.reload
        classifier = described_class.new(comment)

        expect do
          classifier.call(threshold: 0.14)
        end.to change(ConceptMembership, :count).by(-2)

        expect(comment.concepts).to be_empty
      end
    end

    context "with concept-specific thresholds" do
      let!(:concept_with_custom) { create(:concept, anchor_embedding: embedding2, similarity_threshold: 0.005) }

      it "respects the concept-specific threshold instead of default" do
        # embedding1 and embedding2 are slightly different.
        # concept_with_custom has custom threshold 0.005, which is too strict for embedding1.
        # It should not match, while concept1 matches with distance 0.0.
        classifier = described_class.new(article)

        classifier.call

        expect(article.concepts).to include(concept1)
        expect(article.concepts).not_to include(concept_with_custom)
      end
    end
  end
end
