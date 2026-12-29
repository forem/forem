require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Reaction do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:trusted_user, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, published: true, with_tags: false, with_main_image: false)
  end
  let_it_be(:comment, refind: true) { create(:comment, commentable: article, user: author) }
  let_it_be(:prior_articles) do
    create_list(:article, 6, user: author, published: true, with_tags: false, with_main_image: false)
  end

  def create_article_reactions(count, created_at: 2.months.ago)
    now = Time.current
    rows = prior_articles.first(count).map do |prior_article|
      {
        user_id: user.id,
        reactable_id: prior_article.id,
        reactable_type: "Article",
        category: "like",
        status: "valid",
        created_at: created_at,
        updated_at: now
      }
    end
    described_class.insert_all!(rows)
  end

  describe "check_for_reaction_ring callback" do
    before do
      stub_const("Spam::ReactionRingDetector::MIN_REACTIONS_THRESHOLD", 5)
      allow(Spam::ReactionRingDetectionWorker).to receive(:perform_async)
    end

    context "when reaction is not public" do
      let(:user) { trusted_user } # Trusted users can create privileged reactions

      it "does not trigger ring detection" do
        # Create a privileged reaction (not public)
        create(:reaction, user: user, reactable: article, category: "thumbsdown")

        expect(Spam::ReactionRingDetectionWorker).not_to have_received(:perform_async)
      end
    end

    context "when reaction is not on an article" do
      it "does not trigger ring detection" do
        create(:reaction, user: user, reactable: comment, category: "like")

        expect(Spam::ReactionRingDetectionWorker).not_to have_received(:perform_async)
      end
    end

    context "when user has insufficient reactions" do
      it "does not trigger ring detection" do
        create(:reaction, user: user, reactable: article, category: "like")

        expect(Spam::ReactionRingDetectionWorker).not_to have_received(:perform_async)
      end
    end

    context "when user has sufficient reactions and creates a public reaction on article" do
      before do
        # Create enough reactions to meet the threshold over 3 months
        create_article_reactions(4)
      end

      it "triggers ring detection for public reaction categories", :aggregate_failures do
        create(:reaction, user: user, reactable: article, category: "like")
        create(:reaction, user: user, reactable: article, category: "unicorn")

        expect(Spam::ReactionRingDetectionWorker).to have_received(:perform_async).with(user.id).twice
      end
    end

    context "when user has old reactions outside 3-month window" do
      before do
        # Create reactions older than 3 months
        create_article_reactions(6, created_at: 4.months.ago)
      end

      it "does not trigger ring detection" do
        create(:reaction, user: user, reactable: article, category: "like")

        expect(Spam::ReactionRingDetectionWorker).not_to have_received(:perform_async)
      end
    end
  end
end
