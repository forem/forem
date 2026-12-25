require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe PageView do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end

  let(:page_view) { create(:page_view, article: article, user: author, referrer: "http://example.com/page") }

  it { is_expected.to belong_to(:user).optional }
  it { is_expected.to belong_to(:article).optional }

  context "when callbacks are triggered before create" do
    describe "#domain" do
      it "is automatically set when a new page view is created" do
        expect(page_view.domain).to eq("example.com")
      end
    end

    describe "#path" do
      it "is automatically set when a new page view is created" do
        expect(page_view.path).to eq("/page")
      end
    end
  end

  describe "#enqueue_article_activity_update callback" do
    it "enqueues UpdateArticleActivityWorker for article page views" do
      allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)
      create(:page_view, article: article, user: author)
      expect(Articles::UpdateArticleActivityWorker)
        .to have_received(:perform_async)
        .with(article.id, "page_view", "create", hash_including("iso", "domain"))
    end

    it "does not enqueue when article_id is nil (non-article page view)" do
      allow(Articles::UpdateArticleActivityWorker).to receive(:perform_async)
      described_class.create!(article_id: nil, counts_for_number_of_views: 1, time_tracked_in_seconds: 0)
      expect(Articles::UpdateArticleActivityWorker).not_to have_received(:perform_async)
    end
  end
end
