require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Metrics::RecordDailyUsageWorker, type: :worker do
  let_it_be(:third_user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil, comments_count: 0)
  end
  let_it_be(:first_article, refind: true) do
    create(:article, user: third_user, score: 15, nth_published_by_author: 1, comment_score: 25,
                     with_tags: false, with_main_image: false)
  end

  include_examples "#enqueues_on_correct_queue", "low_priority", 1

  describe "#perform" do
    let_it_be(:user, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
    let_it_be(:second_user, refind: true) { create(:user, :without_profile, profile_image: nil, comments_count: 2) }
    let_it_be(:first_user, refind: true) { create(:user, :without_profile, profile_image: nil, comments_count: 1) }
    let_it_be(:second_article, refind: true) do
      create(:article, user: third_user, score: 5, nth_published_by_author: 2, comment_score: 0,
                       with_tags: false, with_main_image: false)
    end
    let_it_be(:third_article, refind: true) do
      create(:article, user: third_user, score: 38, nth_published_by_author: 3, comment_score: 2,
                       with_tags: false, with_main_image: false)
    end
    let_it_be(:reaction) { create(:reaction, category: "vomit", user: user, reactable: first_article) }
    let_it_be(:feedback_message) { create(:feedback_message, :abuse_report) }

    before do
      allow(ForemStatsClient).to receive(:count)
      described_class.new.perform
    end

    it "logs articles with at least 15 score" do
      expect(
        ForemStatsClient,
      ).to have_received(:count).with("articles.min_15_score_past_24h", 2, tags: Array).at_least(1)
    end

    it "logs articles with at least comment 15 score" do
      expect(
        ForemStatsClient,
      ).to have_received(:count).with("articles.min_15_comment_score_past_24h", 1, tags: Array).at_least(1)
    end

    it "records first articles" do
      expect(
        ForemStatsClient,
      ).to have_received(:count).with("articles.first_past_24h", 1, tags: Array).at_least(1)
    end

    it "records new users with at least one comment" do
      expect(
        ForemStatsClient,
      ).to have_received(:count).with("users.new_min_1_comment_past_24h", 2, tags: Array).at_least(1)
    end

    it "records negative reactions" do
      expect(
        ForemStatsClient,
      ).to have_received(:count).with("reactions.negative_past_24h", 1, tags: Array).at_least(1)
    end

    it "records report feedback_messages" do
      expect(
        ForemStatsClient,
      ).to have_received(:count).with("feedback_messages.reports_past_24_hours", 1, tags: Array).at_least(1)
    end
  end

  describe "weekly active days aggregation" do
    let(:established_user) { create(:user, :without_profile, profile_image: nil, registered_at: 30.days.ago) }
    let(:second_established_user) { create(:user, :without_profile, profile_image: nil, registered_at: 20.days.ago) }
    let(:new_cohort_user) { create(:user, :without_profile, profile_image: nil, registered_at: 7.days.ago - 12.hours) }
    let(:too_recent_user) { create(:user, :without_profile, profile_image: nil, registered_at: 2.days.ago) }

    before do
      # established_user: 2 views on same day + 1 view 3 days ago => 2 distinct active days
      create(:page_view, article: first_article, user: established_user, created_at: 2.hours.ago)
      create(:page_view, article: first_article, user: established_user, created_at: 3.hours.ago)
      create(:page_view, article: first_article, user: established_user, created_at: 3.days.ago + 1.hour)

      # second_established_user: 1 active day
      create(:page_view, article: first_article, user: second_established_user, created_at: 1.day.ago - 1.hour)

      # new_cohort_user (registered 7-8 days ago): 2 distinct active days (counted in both established and new)
      create(:page_view, article: first_article, user: new_cohort_user, created_at: 4.hours.ago)
      create(:page_view, article: first_article, user: new_cohort_user, created_at: 5.days.ago + 2.hours)

      # Excluded rows: too-recent user, anonymous view, and view older than 7 days
      create(:page_view, article: first_article, user: too_recent_user, created_at: 2.hours.ago)
      create(:page_view, article: first_article, user: nil, created_at: 2.hours.ago)
      create(:page_view, article: first_article, user: second_established_user, created_at: 9.days.ago)

      allow(ForemStatsClient).to receive(:count)
    end

    it "computes established and new active-day distributions in a single CTE query", :aggregate_failures do
      page_view_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        page_view_queries << payload[:sql] if payload[:sql].include?("page_views")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.new.perform
      end

      expect(page_view_queries.size).to eq(1)
      expect(page_view_queries.first).to include("WITH active_days_per_user AS")

      expect(ForemStatsClient).to have_received(:count).with(
        "users.active_days_past_week",
        1,
        tags: ["resource:users", "group:established", "day_count:1"],
      )
      expect(ForemStatsClient).to have_received(:count).with(
        "users.active_days_past_week",
        2,
        tags: ["resource:users", "group:established", "day_count:2"],
      )
      expect(ForemStatsClient).to have_received(:count).with(
        "users.active_days_past_week",
        1,
        tags: ["resource:users", "group:new", "day_count:2"],
      )
      expect(ForemStatsClient).not_to have_received(:count).with(
        "users.active_days_past_week",
        anything,
        tags: ["resource:users", "group:new", "day_count:1"],
      )
    end
  end
end
