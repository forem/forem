require "rails_helper"

RSpec.describe Admin::StatsData do
  describe "#call" do
    let(:user) { create(:user, registered_at: 10.days.ago) }

    before do
      # Clean up to avoid test pollution
      Article.delete_all
      Comment.delete_all
      Reaction.delete_all
      User.delete_all
    end

    it "returns stats for the specified period", :aggregate_failures do
      article1 = create(:article, :past, past_published_at: 3.days.ago, user: user)
      article2 = create(:article, :past, past_published_at: 5.days.ago, user: user)
      article3 = create(:article, :past, past_published_at: 10.days.ago, user: user)
      create(:comment, commentable: article1, created_at: 2.days.ago, user: user)
      create(:comment, commentable: article3, created_at: 12.days.ago, user: user)
      create(:reaction, reactable: article2, created_at: 4.days.ago, user: user)

      # Create a new user within the time period
      create(:user, registered_at: 1.day.ago)

      stats = described_class.new(7).call

      expect(stats[:published_posts]).to eq(2)
      expect(stats[:comments]).to eq(1)
      expect(stats[:public_reactions]).to eq(1)
      expect(stats[:new_users]).to eq(1)
      expect(stats[:period]).to eq(7)
    end

    it "returns stats for 30 days", :aggregate_failures do
      create(:article, :past, past_published_at: 15.days.ago, user: user)
      create(:article, :past, past_published_at: 35.days.ago, user: user)

      stats = described_class.new(30).call

      expect(stats[:published_posts]).to eq(1)
      expect(stats[:period]).to eq(30)
    end

    it "returns stats for 90 days", :aggregate_failures do
      create(:article, :past, past_published_at: 50.days.ago, user: user)
      create(:article, :past, past_published_at: 100.days.ago, user: user)

      stats = described_class.new(90).call

      expect(stats[:published_posts]).to eq(1)
      expect(stats[:period]).to eq(90)
    end

    it "defaults to 7 days if no period is specified" do
      stats = described_class.new.call

      expect(stats[:period]).to eq(7)
    end

    it "includes data from the start of the period to now" do
      # Create article at exactly 7 days ago (beginning of day)
      create(:article, :past, past_published_at: 7.days.ago.beginning_of_day, user: user)
      # Create article at 8 days ago (should not be included)
      create(:article, :past, past_published_at: 8.days.ago, user: user)

      stats = described_class.new(7).call

      expect(stats[:published_posts]).to eq(1)
    end

    it "counts only public reactions" do
      article = create(:article, user: user)
      create(:reaction, reactable: article, created_at: 2.days.ago, category: "like", user: user)
      create(:reaction, reactable: article, created_at: 3.days.ago, category: "unicorn", user: user)
      create(:reaction, reactable: article, created_at: 1.day.ago, category: "readinglist", user: user)

      stats = described_class.new(7).call

      expect(stats[:public_reactions]).to eq(2)
    end

    it "bounds new_users lookup by created_at to leverage index_users_on_created_at", :aggregate_failures do
      create(:user, created_at: 10.days.ago, registered_at: 10.days.ago)
      create(:user, created_at: 2.days.ago, registered_at: 2.days.ago)

      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql] if payload[:sql].include?('FROM "users"')
      end

      stats = described_class.new(7).call
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(stats[:new_users]).to eq(1)
      expect(queries.last).to include("created_at >=")
    end

    it "caches completed historical days and only re-queries today on subsequent calls", :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

      article_past = create(:article, :past, past_published_at: 3.days.ago, user: user)
      create(:comment, commentable: article_past, created_at: 2.days.ago, user: user)
      create(:reaction, reactable: article_past, created_at: 2.days.ago, category: "like", user: user)
      create(:user, created_at: 2.days.ago, registered_at: 2.days.ago)

      first_stats = described_class.new(7).call
      expect(first_stats).to eq(
        published_posts: 1,
        comments: 1,
        public_reactions: 1,
        new_users: 1,
        period: 7,
      )

      article_today = create(:article, :past, past_published_at: Time.current, user: user)
      create(:comment, commentable: article_today, created_at: Time.current, user: user)
      create(:reaction, reactable: article_today, created_at: Time.current, category: "like", user: user)
      create(:user, created_at: Time.current, registered_at: Time.current)

      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql] if payload[:sql].include?("COUNT(*)")
      end

      second_stats = described_class.new(7).call
      ActiveSupport::Notifications.unsubscribe(subscriber)

      expect(second_stats).to eq(
        published_posts: 2,
        comments: 2,
        public_reactions: 2,
        new_users: 2,
        period: 7,
      )
      expect(queries.size).to eq(4)
    end

    it "does not double-count records at the beginning_of_day boundary", :aggregate_failures do
      boundary = Time.current.beginning_of_day
      create(:article, :past, past_published_at: boundary, user: user)
      create(:user, created_at: boundary, registered_at: boundary)

      stats = described_class.new(7).call

      expect(stats[:published_posts]).to eq(1)
      expect(stats[:new_users]).to eq(1)
    end

    it "counts users created shortly before midnight who register today" do
      Timecop.freeze(Time.zone.local(2026, 6, 15, 12, 0, 0)) do
        boundary = Time.current.beginning_of_day
        create(:user, created_at: boundary - 5.minutes, registered_at: boundary + 5.minutes)

        stats = described_class.new(7).call

        expect(stats[:new_users]).to eq(1)
      end
    end
  end
end
