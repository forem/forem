require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe LinkedDomains::UpdateScoreWorker do
  subject(:worker) { described_class.new }

  describe "#perform" do
    before_all { RequestStore.clear! }

    let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:article1) { create(:article, user: author, score: 10, with_tags: false, with_main_image: false) }
    let_it_be(:article2) { create(:article, user: author, score: 20, with_tags: false, with_main_image: false) }
    let_it_be(:domain, refind: true) { LinkedDomain.create!(host: "example.com", score_updated_at: 2.hours.ago) }

    before_all do
      WebpageReference.create!(record: article1, linked_domain: domain, url: "https://example.com/page1")
      WebpageReference.create!(record: article2, linked_domain: domain, url: "https://example.com/page2")
    end

    before { Sidekiq::Testing.fake! }

    it "updates the net score of the domain" do
      expect do
        worker.perform(domain.id)
      end.to change { domain.reload.net_score }.to(30)
    end

    context "when multiple linked articles have the same score" do
      let(:article3) { create(:article, user: author, score: 10, with_tags: false, with_main_image: false) }

      before do
        WebpageReference.create!(record: article3, linked_domain: domain, url: "https://example.com/page3")
      end

      it "includes both articles in the domain net_score" do
        expect do
          worker.perform(domain.id)
        end.to change { domain.reload.net_score }.to(40) # 10 + 20 + 10
      end
    end

    it "updates the score_updated_at timestamp" do
      expect do
        worker.perform(domain.id)
      end.to change { domain.reload.score_updated_at }
    end

    context "when the domain was updated recently" do
      before do
        domain.update!(score_updated_at: 10.minutes.ago)
      end

      it "does not update the net_score immediately" do
        expect do
          worker.perform(domain.id)
        end.not_to change { domain.reload.net_score }
      end

      it "reschedules itself for the end of the 1 hour window" do
        allow(described_class).to receive(:perform_in)

        worker.perform(domain.id)

        expect(described_class).to have_received(:perform_in).with(a_value_within(1.minute).of(50.minutes), domain.id)
      end
    end

    context "when score_updated_at is nil" do
      before { domain.update!(score_updated_at: nil) }

      it "updates the net score of the domain immediately" do
        expect do
          worker.perform(domain.id)
        end.to change { domain.reload.net_score }.to(30)
      end
    end

    context "when the domain is marked as ignored" do
      before do
        domain.update!(manual_setting: "ignored", score_updated_at: 2.hours.ago)
      end

      it "skips the score recalculation entirely" do
        allow(Article).to receive(:where)

        expect do
          worker.perform(domain.id)
        end.not_to change { domain.reload.score_updated_at }
        expect(Article).not_to have_received(:where)
      end
    end
  end
end
