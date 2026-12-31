require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Concepts::DailyMetricsWorker, type: :worker do
  before_all { RequestStore.clear! }

  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:reactor, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:concept, refind: true) { create(:concept) }
  let_it_be(:article, refind: true) do
    art = create(:article, user: author, published: true, with_tags: false, with_main_image: false)
    art.update_column(:published_at, 1.day.ago)
    art
  end
  let_it_be(:unmapped_article, refind: true) do
    create(:article, user: author, published: true, with_tags: false, with_main_image: false)
  end
  let_it_be(:comment_mapped, refind: true) do
    com = create(:comment, user: author, commentable: unmapped_article)
    com.update_column(:created_at, 1.day.ago)
    com
  end

  before_all do
    create(:concept_membership, concept: concept, record: article)
    create(:concept_membership, concept: concept, record: comment_mapped)

    # Add page views for yesterday
    create(:page_view, article: article, user: reactor, counts_for_number_of_views: 10, created_at: 1.day.ago)
    create(:page_view, article: article, user: reactor, counts_for_number_of_views: 5, created_at: 1.day.ago)

    # Add reactions for yesterday:
    # 2 on the article
    create(:reaction, reactable: article, user: reactor, category: "like", created_at: 1.day.ago)
    create(:reaction, reactable: article, user: reactor, category: "unicorn", created_at: 1.day.ago)
    # 1 on the mapped comment
    create(:reaction, reactable: comment_mapped, user: reactor, category: "like", created_at: 1.day.ago)

    # Add comment for yesterday:
    # 1 under the mapped article (not directly mapped itself)
    create(:comment, commentable: article, user: reactor, created_at: 1.day.ago)

    # Add page view for today to make sure yesterday's query doesn't capture it
    create(:page_view, article: article, user: reactor, counts_for_number_of_views: 100, created_at: Time.current)
  end

  it "aggregates metrics for yesterday and computes popularity score" do
    expect do
      described_class.new.perform
    end.to change(ConceptDailyMetric, :count).by(1)

    metric = ConceptDailyMetric.last
    expect(metric.concept).to eq(concept)
    expect(metric.date).to eq(Date.yesterday)
    expect(metric.articles_count).to eq(1) # article published 1 day ago
    expect(metric.page_views).to eq(15) # 10 + 5
    expect(metric.reactions_count).to eq(3) # 2 on article + 1 on mapped comment
    # comments_count: 1 (directly mapped comment_mapped) + 1 (under article) = 2
    expect(metric.comments_count).to eq(2)

    # score = (articles_count * 10) + (reactions * 1) + (comments * 2) + (views * 0.1)
    # score = (1 * 10) + (3 * 1) + (2 * 2) + (15 * 0.1) = 10 + 3 + 4 + 1.5 = 18.5
    expect(metric.popularity_score).to eq(18.5)
  end

  it "supports backfilling for a specific date string" do
    target_date = "2026-05-15"
    target_time = Time.zone.parse(target_date)

    # Clean up default setup or modify its dates
    article.update_column(:published_at, target_time + 4.hours)
    comment_mapped.update_column(:created_at, target_time + 1.hour)
    PageView.update_all(created_at: target_time + 2.hours)
    Reaction.update_all(created_at: target_time + 3.hours)
    Comment.update_all(created_at: target_time + 4.hours)

    described_class.new.perform(target_date)

    metric = ConceptDailyMetric.find_by(date: target_date)
    expect(metric).to be_present
    expect(metric.articles_count).to eq(1)
    expect(metric.page_views).to eq(115) # 10 + 5 + 100
  end

  it "bails out cleanly on an invalid date string format" do
    allow(Rails.logger).to receive(:error)
    expect do
      described_class.new.perform("invalid-date-format")
    end.not_to change(ConceptDailyMetric, :count)

    expect(Rails.logger).to have_received(:error).with(/invalid date_str/)
  end

  it "aggregates independently across multiple concepts, shared articles, and inactive concepts", :aggregate_failures do
    other_concept = create(:concept)
    inactive_concept = create(:concept)
    create(:concept_membership, concept: other_concept, record: article)

    described_class.new.perform

    primary_metric = ConceptDailyMetric.find_by!(concept: concept, date: Date.yesterday)
    other_metric = ConceptDailyMetric.find_by!(concept: other_concept, date: Date.yesterday)
    inactive_metric = ConceptDailyMetric.find_by!(concept: inactive_concept, date: Date.yesterday)

    expect(primary_metric.articles_count).to eq(1)
    expect(primary_metric.comments_count).to eq(2)

    expect(other_metric.articles_count).to eq(1)
    expect(other_metric.page_views).to eq(15)
    expect(other_metric.reactions_count).to eq(2)
    expect(other_metric.comments_count).to eq(1)

    expect(inactive_metric.articles_count).to eq(0)
    expect(inactive_metric.page_views).to eq(0)
    expect(inactive_metric.reactions_count).to eq(0)
    expect(inactive_metric.comments_count).to eq(0)
    expect(inactive_metric.popularity_score).to eq(0.0)
  end

  it "preserves created_at when re-run for an existing concept and date" do
    described_class.new.perform
    metric = ConceptDailyMetric.find_by!(concept: concept, date: Date.yesterday)
    original_created_at = 2.hours.ago.change(usec: 0)
    metric.update_column(:created_at, original_created_at)

    create(:page_view, article: article, user: reactor, counts_for_number_of_views: 5, created_at: 1.day.ago)
    described_class.new.perform

    metric.reload
    expect(metric.page_views).to eq(20)
    expect(metric.created_at).to eq(original_created_at)
  end
end
