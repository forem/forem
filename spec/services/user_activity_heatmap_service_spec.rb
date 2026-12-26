require "rails_helper"

RSpec.describe UserActivityHeatmapService do
  let(:user) { create(:user) }
  let(:today) { Date.current }
  let(:service) { described_class.new(user, end_date: today) }

  # Articles validate against backdated published_at (>15 min in the past).
  # The heatmap, by design, asks about the past, so tests need to put records
  # at historical timestamps. We bypass validation with `update_columns` after
  # the record is created so the date assertions exercise the actual SQL
  # grouping rather than the validator.
  def backdate_article(article, published_at)
    article.update_columns(published_at: published_at)
    article
  end

  def noon_for(date)
    Time.zone.local(date.year, date.month, date.day, 12)
  end

  describe "#call" do
    ["Asia/Karachi", "America/New_York"].each do |zone|
      it "groups activity within the configured calendar day in #{zone}", :aggregate_failures do
        Time.use_zone(zone) do
          date = Date.new(2024, 3, 10)
          article = create(:article, user: user, published: true)
          backdate_article(article, Time.zone.local(2024, 3, 10, 0, 30))
          comment = create(:comment, user: user)
          comment.update_columns(created_at: Time.zone.local(2024, 3, 10, 23, 30))
          reaction = create(:reaction, user: user, category: "like")
          reaction.update_columns(created_at: Time.zone.local(2024, 3, 10, 12))
          outside = create(:comment, user: user)
          outside.update_columns(created_at: Time.zone.local(2024, 3, 11, 0, 1))

          payload = described_class.new(user, end_date: date, days: 1).call
          expected = { articles: 1, comments: 1, reactions: 1, total: 3 }
          expect(payload[:days]).to eq([expected.merge(date: date.iso8601)])
          expect(payload[:totals]).to eq(expected)
          expect(payload[:max]).to eq(3)
        end
      end
    end

    it "does not reuse cached article counts from another subforem", :aggregate_failures do
      allow(Subforem).to receive(:disabled_by_env?).and_return(false)
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      subforem_a = create(:subforem)
      subforem_b = create(:subforem)
      original_subforem = RequestStore.store[:subforem_id]

      Time.use_zone("UTC") do
        date = Date.new(2024, 3, 10)
        article = create(:article, user: user, published: true, subforem_id: subforem_a.id)
        backdate_article(article, Time.zone.local(2024, 3, 10, 12))

        RequestStore.store[:subforem_id] = subforem_a.id
        expect(described_class.new(user, end_date: date, days: 1).call[:totals][:articles]).to eq(1)

        RequestStore.store[:subforem_id] = subforem_b.id
        expect(described_class.new(user, end_date: date, days: 1).call[:totals][:articles]).to eq(0)
      end
    ensure
      RequestStore.store[:subforem_id] = original_subforem
    end

    it "does not reuse a cached day calculated in a different time zone", :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      date = Date.new(2024, 3, 10)
      article = create(:article, user: user, published: true)
      backdate_article(article, Time.utc(2024, 3, 9, 23, 30))

      Time.use_zone("UTC") do
        expect(described_class.new(user, end_date: date, days: 1).call[:totals][:articles]).to eq(0)
      end
      Time.use_zone("Asia/Karachi") do
        payload = described_class.new(user, end_date: date, days: 1).call
        expect(payload[:days].sole[:articles]).to eq(1)
        expect(payload[:totals][:articles]).to eq(1)
      end
    end

    it "uses local calendar buckets with the Ruby payload builder", :aggregate_failures do
      allow(ForemNative).to receive(:build_activity_heatmap_payload).and_return(nil)

      Time.use_zone("Asia/Karachi") do
        date = Date.new(2024, 3, 10)
        comment = create(:comment, user: user)
        comment.update_columns(created_at: Time.zone.local(2024, 3, 10, 0, 30))

        payload = described_class.new(user, end_date: date, days: 1).call
        expect(payload[:days].sole).to include(date: date.iso8601, comments: 1, total: 1)
        expect(payload[:totals]).to eq(articles: 0, comments: 1, reactions: 0, total: 1)
      end
    end

    it "returns a fully-padded 365-day window" do
      payload = service.call

      expect(payload[:start_date]).to eq((today - 364.days).iso8601)
      expect(payload[:end_date]).to eq(today.iso8601)
      expect(payload[:days].length).to eq(365)
      expect(payload[:days].first[:date]).to eq((today - 364.days).iso8601)
      expect(payload[:days].last[:date]).to eq(today.iso8601)
    end

    it "includes per-day breakdowns and totals" do
      article_day = today - 5.days
      comment_day = today - 4.days
      reaction_day = today - 3.days

      article = create(:article, user: user, published: true)
      backdate_article(article, noon_for(article_day))
      comment = create(:comment, user: user)
      comment.update_columns(created_at: noon_for(comment_day))
      r1 = create(:reaction, user: user, category: "like")
      r2 = create(:reaction, user: user, category: "unicorn")
      r1.update_columns(created_at: noon_for(reaction_day))
      r2.update_columns(created_at: noon_for(reaction_day))

      payload = service.call

      bucket = ->(date) { payload[:days].detect { |d| d[:date] == date.iso8601 } }
      expect(bucket.call(article_day)).to include(articles: 1, total: 1)
      expect(bucket.call(comment_day)).to include(comments: 1, total: 1)
      expect(bucket.call(reaction_day)).to include(reactions: 2, total: 2)

      expect(payload[:totals]).to eq(articles: 1, comments: 1, reactions: 2, total: 4)
      expect(payload[:max]).to eq(2)
    end

    it "excludes unpublished articles, deleted comments, and non-public reactions" do
      create(:article, user: user, published: false, published_at: nil)
      deleted = create(:comment, user: user)
      deleted.update_columns(deleted: true)
      # readinglist is explicitly excluded from the `public_category` scope
      # the heatmap uses; ensures we only count visible-to-public reactions.
      create(:reading_reaction, user: user)

      payload = service.call

      expect(payload[:totals]).to eq(articles: 0, comments: 0, reactions: 0, total: 0)
      expect(payload[:max]).to eq(0)
    end

    it "excludes activity outside the window" do
      article = create(:article, user: user, published: true)
      backdate_article(article, noon_for(today - 400.days))
      future_comment = create(:comment, user: user)
      future_comment.update_columns(created_at: noon_for(today + 1.day))

      payload = service.call

      expect(payload[:totals][:total]).to eq(0)
    end

    it "ignores other users' activity" do
      other = create(:user)
      article = create(:article, user: other, published: true)
      backdate_article(article, noon_for(today - 1.day))

      payload = service.call

      expect(payload[:totals][:total]).to eq(0)
    end

    it "clamps end_date to today so future dates can't be queried" do
      future = described_class.new(user, end_date: Date.current + 30.days)

      payload = future.call

      expect(Date.parse(payload[:end_date])).to eq(Date.current)
    end

    it "honors a custom historical end_date" do
      historical_end = Date.new(2024, 12, 31)
      in_window = create(:article, user: user, published: true)
      backdate_article(in_window, Time.zone.local(2024, 6, 15))
      out_of_window = create(:article, user: user, published: true)
      backdate_article(out_of_window, Time.zone.local(2025, 1, 1))

      payload = described_class.new(user, end_date: historical_end).call

      expect(payload[:end_date]).to eq("2024-12-31")
      expect(payload[:start_date]).to eq("2024-01-02")
      expect(payload[:totals][:articles]).to eq(1)
    end

    it "uses a longer cache TTL for past windows than rolling windows" do
      expect(described_class::CACHE_TTL_HISTORICAL).to be > described_class::CACHE_TTL_ROLLING

      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)
      allow(cache).to receive(:fetch).and_call_original

      described_class.new(user, end_date: Date.current - 2.years).call

      expect(cache).to have_received(:fetch).with(anything, expires_in: described_class::CACHE_TTL_HISTORICAL)
    end

    it "varies the cache key by end_date so years are cached independently" do
      cache = ActiveSupport::Cache::MemoryStore.new
      allow(Rails).to receive(:cache).and_return(cache)

      described_class.new(user, end_date: Date.new(2025, 12, 31)).call
      described_class.new(user, end_date: Date.new(2024, 12, 31)).call

      keys = cache.instance_variable_get(:@data).keys
      expect(keys.count { |k| k.include?("user-activity-heatmap-v2") }).to eq(2)
    end
  end
end
