require "rails_helper"

RSpec.describe Follows::UpdatePointsWorker, type: :worker do
  include_examples "#enqueues_on_correct_queue", "low_priority", 1

  describe "#perform" do
    let(:worker) { subject }

    let(:user) { create(:user) }
    let(:tag) { create(:tag, name: "tag") }
    let(:second_tag) { create(:tag, name: "secondtag") }
    let(:third_tag) { create(:tag, name: "thirdtag") }
    let(:article) { create(:article, tags: [tag.name]) }
    let(:second_article) { create(:article, tags: [tag.name]) }
    let(:reaction) { create(:reaction, reactable: article, user: user) }
    let(:page_view) { create(:page_view, user: user, article: article, time_tracked_in_seconds: 100) }

    before do
      Rails.cache.clear
      allow(worker).to receive(:cached_app_wide_top_tag_names).and_return([tag.name, second_tag.name, third_tag.name])
      page_view

      user.follow(second_tag)
      user.follow(tag)
      article.save
    end

    it "calculates scores", :aggregate_failures do
      follow = Follow.last
      follow.update_column(:explicit_points, 2.2)
      worker.perform(reaction.reactable_id, reaction.user_id)
      follow.reload

      expect(follow.implicit_points).to be > 0
      expect(follow.reload.points.round(2)).to eq (follow.implicit_points + follow.explicit_points).round(2)
    end

    it "has higher score with more long page views" do
      follow = Follow.last
      worker.perform(reaction.reactable_id, reaction.user_id)
      follow.reload
      first_implicit_score = follow.implicit_points

      create(:page_view, user: user, article: second_article, time_tracked_in_seconds: 100)

      worker.perform(reaction.reactable_id, reaction.user_id)
      follow.reload

      expect(follow.implicit_points).to be > first_implicit_score
    end

    it "has higher score with more reactions" do
      follow = Follow.last
      worker.perform(reaction.reactable_id, reaction.user_id)
      follow.reload
      first_implicit_score = follow.implicit_points

      create(:reaction, reactable: second_article, user: user)

      worker.perform(reaction.reactable_id, reaction.user_id)
      follow.reload

      expect(follow.implicit_points).to be > first_implicit_score
    end

    it "avoids querying taggings and bounds reaction and page_view queries with fenced SQL limits" do
      create(:reaction, reactable: second_article, user: user)
      create(:page_view, user: user, article: create(:article, tags: [second_tag.name]), time_tracked_in_seconds: 100)

      queries = []
      callback = lambda do |*, payload|
        queries << payload[:sql]
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        worker.calculate_implicit_points(tag, user)
      end

      expect(queries.count { |sql| sql.include?('FROM "taggings"') }).to eq(0)
      reaction_query = queries.detect { |sql| sql.include?('FROM "reactions"') }
      page_view_query = queries.detect { |sql| sql.include?('FROM "page_views"') }
      expect(reaction_query).to include("ORDER BY id + 0 DESC", "LIMIT")
      expect(page_view_query).to include("ORDER BY id + 0 DESC", "LIMIT")
    end

    it "hoists recent_tag_counts once per job across multiple followed tags" do
      multi_tag_article = create(:article, tags: [tag.name, second_tag.name])
      queries = []
      callback = lambda do |*, payload|
        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        worker.perform(multi_tag_article.id, user.id)
      end

      expect(queries.count { |sql| sql.include?('FROM "reactions"') }).to eq(1)
      expect(queries.count { |sql| sql.include?('FROM "page_views"') }).to eq(1)
    end

    it "counts only the newest 100 qualifying reactions and page views per source", :aggregate_failures do
      fresh_user = create(:user)
      old_reaction_article = create(:article, tags: [third_tag.name])
      newest_reaction_article = create(:article, tags: [second_tag.name])
      old_view_article = create(:article, tags: [third_tag.name])
      newest_view_article = create(:article, tags: [tag.name])
      now = Time.current

      reaction_rows = [
        {
          user_id: fresh_user.id,
          reactable_id: old_reaction_article.id,
          reactable_type: "Article",
          category: "like",
          points: 1.0,
          status: "valid",
          created_at: now,
          updated_at: now
        },
      ] + (1..99).map do |offset|
        {
          user_id: fresh_user.id,
          reactable_id: 900_000_000 + offset,
          reactable_type: "Article",
          category: "like",
          points: 1.0,
          status: "valid",
          created_at: now,
          updated_at: now
        }
      end + [
        {
          user_id: fresh_user.id,
          reactable_id: newest_reaction_article.id,
          reactable_type: "Article",
          category: "like",
          points: 1.0,
          status: "valid",
          created_at: now,
          updated_at: now
        },
      ]
      Reaction.insert_all!(reaction_rows)

      page_view_rows = [
        {
          user_id: fresh_user.id,
          article_id: old_view_article.id,
          time_tracked_in_seconds: 60,
          created_at: now,
          updated_at: now
        },
      ] + Array.new(100) do
        {
          user_id: fresh_user.id,
          article_id: newest_view_article.id,
          time_tracked_in_seconds: 60,
          created_at: now,
          updated_at: now
        }
      end
      PageView.insert_all!(page_view_rows)

      counts = worker.recent_tag_counts(fresh_user)

      expect(counts[second_tag.name]).to eq(1)
      expect(counts[tag.name]).to eq(1)
      expect(counts[third_tag.name]).to eq(0)
    end

    it "bumps down tag follow points not included in this calc" do
      follow = Follow.first
      worker.perform(reaction.reactable_id, reaction.user_id)

      expect(follow.reload.points.round(2)).to eq(0.98)
    end

    it "applies inverse bonus to slightly penalize more popular tags" do
      allow(worker).to receive(:cached_app_wide_top_tag_names).and_call_original
      follow = Follow.last
      tag.update_column(:hotness_score, 1000)
      second_tag.update_column(:hotness_score, 100)
      Rails.cache.clear
      worker.perform(reaction.reactable_id, reaction.user_id)
      follow.reload
      original_points = follow.points
      tag.update_column(:hotness_score, 50)
      Rails.cache.clear
      worker.perform(reaction.reactable_id, reaction.user_id)

      expect(follow.reload.points).to be > original_points # should be higher because tag is now less popular
    end
  end
end
