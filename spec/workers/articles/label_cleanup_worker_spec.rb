require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::LabelCleanupWorker, type: :worker do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }

  let(:worker) { described_class.new }

  def create_cleanup_article(published_at:, automod_label: "no_moderation_label", score: 0, published: true)
    now = Time.current.utc
    token = SecureRandom.hex(6)
    slug = "cleanup-article-#{token}"
    id = Article.insert!(
      {
        user_id: user.id,
        title: "Cleanup Article #{token}",
        slug: slug,
        path: "/#{user.username}/#{slug}",
        published: published,
        published_at: published_at,
        automod_label: Article.automod_labels.fetch(automod_label.to_s),
        score: score,
        created_at: now,
        updated_at: now
      },
      returning: %i[id],
    ).rows.first.first
    Article.find(id)
  end

  def perform_cleanup
    allow(Articles::HandleSpamWorker).to receive(:perform_async)
    allow(Rails.logger).to receive(:info)
    worker.perform
  end

  describe "#perform" do
    context "when there are eligible articles" do
      it "processes eligible articles, enqueues HandleSpamWorker jobs, and logs progress", :aggregate_failures do
        article1 = create_cleanup_article(published_at: 1.hour.ago)
        article2 = create_cleanup_article(published_at: 2.hours.ago)

        perform_cleanup

        expect(Articles::HandleSpamWorker).to have_received(:perform_async).with(article2.id).ordered
        expect(Articles::HandleSpamWorker).to have_received(:perform_async).with(article1.id).ordered
        expect(Rails.logger).to have_received(:info).with(
          "LabelCleanupWorker: Processing 2 articles with no_moderation_label",
        )
        expect(Rails.logger).to have_received(:info).with(
          "LabelCleanupWorker: Enqueued 2 HandleSpamWorker jobs",
        )
      end

      it "limits to MAX_ARTICLES_PER_RUN when there are more articles", :aggregate_failures do
        stub_const("Articles::LabelCleanupWorker::MAX_ARTICLES_PER_RUN", 2)

        oldest_article = create_cleanup_article(published_at: 3.hours.ago)
        middle_article = create_cleanup_article(published_at: 2.hours.ago)
        newest_article = create_cleanup_article(published_at: 1.hour.ago)

        eligible_articles = worker.__send__(:find_eligible_articles)
        expect(eligible_articles.limit_value).to eq(Articles::LabelCleanupWorker::MAX_ARTICLES_PER_RUN)
        expect(eligible_articles.size).to eq(2)

        perform_cleanup

        expect(Articles::HandleSpamWorker).to have_received(:perform_async).with(oldest_article.id).ordered
        expect(Articles::HandleSpamWorker).to have_received(:perform_async).with(middle_article.id).ordered
        expect(Articles::HandleSpamWorker).not_to have_received(:perform_async).with(newest_article.id)
      end

      it "plucks only article IDs in a single query without hydrating full Article records", :aggregate_failures do
        article1 = create_cleanup_article(published_at: 2.hours.ago)
        article2 = create_cleanup_article(published_at: 1.hour.ago)

        article_queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA"

          article_queries << payload[:sql] if payload[:sql].include?('FROM "articles"')
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          perform_cleanup
        end

        expect(article_queries.size).to eq(1)
        expect(article_queries.first).to include('SELECT "articles"."id"')
        expect(article_queries.first).not_to include(
          '"articles".*', "body_markdown", "body_html", "processed_html", "semantic_embedding"
        )
        expect(Articles::HandleSpamWorker).to have_received(:perform_async).with(article1.id).ordered
        expect(Articles::HandleSpamWorker).to have_received(:perform_async).with(article2.id).ordered
      end
    end

    context "when there are no eligible articles" do
      it "does not enqueue any HandleSpamWorker jobs and logs that none were found", :aggregate_failures do
        perform_cleanup

        expect(Articles::HandleSpamWorker).not_to have_received(:perform_async)
        expect(Rails.logger).to have_received(:info).with(
          "LabelCleanupWorker: No eligible articles found for processing",
        )
      end
    end

    context "when articles exist but are not eligible" do
      it "ignores too-recent, differently labeled, or low-score articles and logs that none were found",
         :aggregate_failures do
        create_cleanup_article(published_at: 5.minutes.ago)
        create_cleanup_article(published_at: 1.hour.ago, automod_label: "okay_and_on_topic")
        create_cleanup_article(published_at: 1.hour.ago, score: -80)

        perform_cleanup

        expect(Articles::HandleSpamWorker).not_to have_received(:perform_async)
        expect(Rails.logger).to have_received(:info).with(
          "LabelCleanupWorker: No eligible articles found for processing",
        )
      end
    end
  end

  describe "private methods" do
    describe "#find_eligible_articles" do
      let!(:eligible_article) { create_cleanup_article(published_at: 1.hour.ago) }
      let!(:older_article) { create_cleanup_article(published_at: 6.hours.ago) }
      let!(:ineligible_article) do
        create_cleanup_article(published_at: 1.hour.ago, automod_label: "okay_and_on_topic")
      end

      it "returns only eligible articles ordered by published_at ascending within MAX_ARTICLES_PER_RUN",
         :aggregate_failures do
        eligible_articles = worker.__send__(:find_eligible_articles)

        expect(eligible_articles).to include(eligible_article)
        expect(eligible_articles).not_to include(ineligible_article)
        expect(eligible_articles.limit_value).to eq(Articles::LabelCleanupWorker::MAX_ARTICLES_PER_RUN)
        expect(eligible_articles.size).to be <= Articles::LabelCleanupWorker::MAX_ARTICLES_PER_RUN
        expect(eligible_articles.to_a).to eq([older_article, eligible_article])
      end
    end
  end

  describe "constants" do
    it "has the correct MAX_ARTICLES_PER_RUN value" do
      expect(Articles::LabelCleanupWorker::MAX_ARTICLES_PER_RUN).to eq(150)
    end
  end
end
