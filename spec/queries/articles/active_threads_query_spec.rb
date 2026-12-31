require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::ActiveThreadsQuery, type: :query do
  before_all { RequestStore.clear! }

  let_it_be(:min_score) { Settings::UserExperience.home_feed_minimum_score }
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:watercooler_article) do
    create(:article, user: author, score: min_score - 1, tags: "watercooler", with_main_image: false)
  end
  let_it_be(:discuss_pool_ids) do
    Array.new(3) do
      create(:article, user: author, tags: "discuss", with_main_image: false)
        .tap { |article| article.update_columns(published: false) }.id
    end
  end
  let(:discuss_pool) { Article.where(id: discuss_pool_ids).order(:id).to_a }

  def publish_discuss_article(**attrs)
    article = discuss_pool.shift
    article.update_columns({ published: true, published_at: Time.current, comments_count: 0,
                             last_comment_at: nil }.merge(attrs))
    article
  end

  describe "::call" do
    context "when time_ago is latest" do
      it "returns the latest article with a good score", :aggregate_failures do
        article = publish_discuss_article(score: min_score + 1)
        publish_discuss_article(published_at: 2.days.ago, score: min_score + 1)

        result = described_class.call(tags: "discuss", time_ago: "latest", count: 10)
        expect(result.length).to eq(2)
        expect(result.first.first).to eq(article.path)
      end

      it "does not return articles below the minimum score threshold", :aggregate_failures do
        publish_discuss_article(score: min_score - 10)
        publish_discuss_article(score: min_score - 1)

        result = described_class.call(tags: "discuss", time_ago: "latest", count: 10)
        expect(result.length).to eq(0)
      end

      it "returns only articles at or above the minimum score", :aggregate_failures do
        good_article = publish_discuss_article(score: min_score)
        publish_discuss_article(score: min_score - 1)

        result = described_class.call(tags: "discuss", time_ago: "latest", count: 10)
        expect(result.length).to eq(1)
        expect(result.first.first).to eq(good_article.path)
      end
    end

    context "when given a precise time" do
      it "returns article ordered_by comment_count based on time", :aggregate_failures do
        time = 2.days.ago
        article = publish_discuss_article(comments_count: 20, published_at: time, score: min_score)
        publish_discuss_article(comments_count: 10, score: min_score)
        publish_discuss_article(published_at: time - 2.days, comments_count: 30, score: min_score)

        result = described_class.call(tags: "discuss", time_ago: time, count: 10)
        expect(result.length).to eq(2)
        expect(result.first.first).to eq(article.path)
      end

      it "excludes articles below minimum score even with high comment counts", :aggregate_failures do
        time = 2.days.ago
        good_article = publish_discuss_article(comments_count: 5, published_at: time, score: min_score)
        publish_discuss_article(comments_count: 100, score: min_score - 10)

        result = described_class.call(tags: "discuss", time_ago: time, count: 10)
        expect(result.length).to eq(1)
        expect(result.first.first).to eq(good_article.path)
      end

      it "respects both time and score filters", :aggregate_failures do
        time = 2.days.ago
        # Article before the time threshold
        publish_discuss_article(comments_count: 20, published_at: time - 1.day, score: min_score + 10)
        # Article after time threshold but below score threshold
        publish_discuss_article(comments_count: 10, published_at: time + 1.hour, score: min_score - 1)

        result = described_class.call(tags: "discuss", time_ago: time, count: 10)
        expect(result.length).to eq(0)
      end
    end

    context "when time_ago is not given" do
      it "returns articles ordered by last_comment_at, not based on time", :aggregate_failures do
        article = publish_discuss_article(last_comment_at: Time.zone.now, score: min_score)
        publish_discuss_article(last_comment_at: nil, score: min_score)

        result = described_class.call(tags: "discuss", time_ago: nil, count: 10)
        expect(result.length).to eq(2)
        expect(result.first.first).to eq(article.path)
      end

      it "excludes articles below minimum score regardless of last_comment_at", :aggregate_failures do
        good_article = publish_discuss_article(last_comment_at: 2.days.ago, score: min_score)
        publish_discuss_article(last_comment_at: Time.zone.now, score: min_score - 10)
        publish_discuss_article(last_comment_at: 1.day.ago, score: min_score - 1)

        result = described_class.call(tags: "discuss", time_ago: nil, count: 10)
        expect(result.length).to eq(1)
        expect(result.first.first).to eq(good_article.path)
      end

      it "respects published_at threshold of 3 days when time_ago is nil", :aggregate_failures do
        # Article published 2 days ago (within threshold)
        recent_article = publish_discuss_article(published_at: 2.days.ago, last_comment_at: 1.day.ago, score: min_score)
        # Article published 4 days ago (outside threshold)
        publish_discuss_article(published_at: 4.days.ago, last_comment_at: Time.zone.now, score: min_score + 10)

        result = described_class.call(tags: "discuss", time_ago: nil, count: 10)
        expect(result.length).to eq(1)
        expect(result.first.first).to eq(recent_article.path)
      end
    end
  end
end
