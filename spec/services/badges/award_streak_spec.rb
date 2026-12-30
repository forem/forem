require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Badges::AwardStreak, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user) }
  let_it_be(:second_user, refind: true) { create(:user) }
  let_it_be(:third_user, refind: true) { create(:user) }

  # Wednesday. The surrounding Monday-start (UTC) calendar weeks begin on
  # Oct 19, Oct 26, Nov 2, Nov 9 and Nov 16 (current week).
  let(:now) { Time.utc(2026, 11, 18, 12, 0, 0) }

  around { |example| Timecop.freeze(now) { example.run } }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if name == :user

    super
  end

  # Inserts minimal published article rows for author and updates articles_count.
  # Badges::AwardStreak queries only (user_id, published, published_at, score) and users.articles_count.
  def publish_many(author, timestamps, score: 0)
    rows = Array(timestamps).map do |at|
      utc_at = at.utc
      {
        user_id: author.id,
        published: true,
        published_at: utc_at,
        score: score,
        created_at: utc_at,
        updated_at: utc_at
      }
    end
    Article.insert_all!(rows)
    User.update_counters(author.id, articles_count: rows.size)
  end

  # Creates a published article for author backdated to at.
  def publish(author, at, score: 0)
    publish_many(author, [at], score: score)
  end

  # Publishes one article in each of the four most recent 7 day windows.
  def publish_rolling_streak(author, score: 0)
    publish_many(author, [26, 19, 12, 5].map { |days| days.days.ago }, score: score)
  end

  context "with the original '4-week-streak' badge slug" do
    before_all { create(:badge, title: "4 Week Streak", slug: "4-week-streak") }

    it "awards badge to users with four straight weeks of articles and does not award it twice",
       :aggregate_failures do
      publish_rolling_streak(user)

      expect { described_class.call(weeks: 4) }.to change { user.reload.badges.size }.by(1)
      expect { described_class.call(weeks: 4) }.not_to change { user.reload.badges.size }
    end

    it "does not award a streak that ended long ago unless historical", :aggregate_failures do
      publish_many(user, [100, 93, 86, 79].map { |days| days.days.ago })

      expect { described_class.call(weeks: 4) }.not_to change { user.reload.badges.size }
      expect { described_class.call(weeks: 4, historical: true) }.to change { user.reload.badges.size }.by(1)
    end

    it "does not award to unqualified users or when week 1 score is at or below MINIMUM_QUALITY",
       :aggregate_failures do
      publish_many(user, [26, 19, 12].map { |days| days.days.ago })
      expect { described_class.call(weeks: 4) }.not_to change { user.reload.badges.size }

      publish(user, 5.days.ago, score: described_class::MINIMUM_QUALITY)
      expect { described_class.call(weeks: 4) }.not_to change(BadgeAchievement, :count)
    end

    it "skips users who already hold the badge in active_authors before scanning weekly history",
       :aggregate_failures do
      publish_rolling_streak(user)
      described_class.call(weeks: 4)
      expect(user.reload.badges.size).to eq(1)

      publish_rolling_streak(second_user)

      article_queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:cached] || payload[:name] == "SCHEMA"
        next unless payload[:sql].include?("FROM articles")

        article_queries << payload[:sql]
      end

      expect do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.call(weeks: 4)
        end
      end.to change(BadgeAchievement, :count).by(1)

      expect(second_user.reload.badges.size).to eq(1)
      expect(article_queries.size).to eq(1)
      expect(article_queries.first).to include("active_authors AS", "NOT EXISTS")
    end
  end

  context "with the '4-week-writing-streak' badge slug" do
    let_it_be(:writing_badge, refind: true) do
      create(:badge, title: "4 Week Writing Streak", slug: "4-week-writing-streak")
    end

    before { publish_rolling_streak(user) }

    it "awards the writing streak badge" do
      described_class.call(weeks: 4)

      expect(user.reload.badges).to contain_exactly(writing_badge)
    end

    it "prefers the writing streak slug when both badges exist" do
      create(:badge, title: "4 Week Streak", slug: "4-week-streak")

      described_class.call(weeks: 4)

      expect(user.reload.badges).to contain_exactly(writing_badge)
    end
  end

  context "when no badge exists for the threshold" do
    it "returns false and awards nothing" do
      publish_rolling_streak(user)

      expect(described_class.call(weeks: 4)).to be(false)
      expect(user.reload.badges).to be_empty
    end
  end

  context "with calendar week drift" do
    before_all { create(:badge, title: "4 Week Streak", slug: "4-week-streak") }

    # Monday of one week, then Sunday of the next: 13 days apart, which the old
    # rolling 7 day windows (counted back from "now") rejected.
    it "awards consecutive Monday-Sunday weeks and rejects skipped or single-week clusters",
       :aggregate_failures do
      skipped_user = second_user
      clustered_user = third_user

      publish_many(
        user,
        [
          Time.utc(2026, 10, 19, 9),  # Monday, week of Oct 19
          Time.utc(2026, 11, 1, 20),  # Sunday, week of Oct 26
          Time.utc(2026, 11, 2, 9),   # Monday, week of Nov 2
          Time.utc(2026, 11, 15, 20), # Sunday, week of Nov 9
        ],
      )
      publish_many(
        skipped_user,
        [
          Time.utc(2026, 10, 19, 9), # week of Oct 19
          Time.utc(2026, 11, 1, 20), # week of Oct 26
          # nothing in the week of Nov 2
          Time.utc(2026, 11, 9, 9),  # week of Nov 9
          Time.utc(2026, 11, 17, 9), # week of Nov 16 (current)
        ],
      )
      publish_many(
        clustered_user,
        [
          Time.utc(2026, 11, 9, 9),
          Time.utc(2026, 11, 10, 9),
          Time.utc(2026, 11, 11, 9),
          Time.utc(2026, 11, 12, 9),
        ],
      )

      described_class.call(weeks: 4)

      expect(user.reload.badges.size).to eq(1)
      expect(skipped_user.reload.badges).to be_empty
      expect(clustered_user.reload.badges).to be_empty
    end
  end

  context "with the bounded recurring scan" do
    before_all { create(:badge, title: "4 Week Streak", slug: "4-week-streak") }

    it "awards streaks inside the scan window and excludes authors without a recent post", :aggregate_failures do
      boundary_user = second_user
      stale_user = third_user

      # Ten consecutive Mondays from Sep 14 to Nov 16; only the last 5 weeks
      # fall inside the recurring history window.
      publish_many(user, Array.new(10) { |i| Time.utc(2026, 11, 16, 9) - i.weeks })
      # Weeks of Oct 19, Oct 26, Nov 2 and Nov 9; Oct 19 00:00 UTC is exactly
      # current_week_start - 4 weeks.
      publish_many(
        boundary_user,
        [Time.utc(2026, 10, 19, 0), Time.utc(2026, 10, 26, 9), Time.utc(2026, 11, 2, 9), Time.utc(2026, 11, 9, 9)],
      )
      # Weeks of Oct 12 to Nov 2: a full streak, but it ended two weeks ago.
      publish_many(stale_user, Array.new(4) { |i| Time.utc(2026, 11, 2, 9) - i.weeks })

      described_class.call(weeks: 4)

      expect(user.reload.badges.size).to eq(1)
      expect(boundary_user.reload.badges.size).to eq(1)
      expect(stale_user.reload.badges).to be_empty
    end

    it "keeps the default statement timeout for recurring runs and raises it for historical runs",
       :aggregate_failures do
      allow(ApplicationRecord.connection).to receive(:execute).and_call_original
      historical_user = second_user
      publish_rolling_streak(user)
      publish_many(historical_user, [100, 93, 86, 79].map { |days| days.days.ago })

      described_class.call(weeks: 4)

      expect(ApplicationRecord.connection).not_to have_received(:execute).with(/SET LOCAL statement_timeout/)
      expect(user.reload.badges.size).to eq(1)

      described_class.call(weeks: 4, historical: true)

      timeout_ms = described_class::HISTORICAL_STATEMENT_TIMEOUT.in_milliseconds.to_i
      expect(ApplicationRecord.connection).to have_received(:execute)
        .with("SET LOCAL statement_timeout = #{timeout_ms}")
      expect(historical_user.reload.badges.size).to eq(1)
    end
  end

  context "with batching and per-user failures" do
    # credits_awarded makes BadgeAchievement#award_credits call Credit.add_to,
    # which gives a class-level seam to simulate a failure for one user.
    let_it_be(:badge, refind: true) do
      create(:badge, title: "4 Week Streak", slug: "4-week-streak", credits_awarded: 5)
    end
    let(:failing_user) { second_user }

    # Makes awarding raise for target only, simulating a transient outage.
    def fail_awards_for(target)
      allow(Credit).to receive(:add_to).and_wrap_original do |original, recipient, amount|
        raise ActiveRecord::ConnectionTimeoutError, "simulated outage" if recipient.id == target.id

        original.call(recipient, amount)
      end
    end

    it "treats a concurrent duplicate award as success when the achievement exists" do
      allow(Rails.error).to receive(:report)
      # Another run awarded the badge after this run computed its candidates.
      create(:badge_achievement, user: user, badge: badge)
      service = described_class.new(weeks: 4, historical: true)
      allow(service).to receive(:qualifying_user_ids).and_return([user.id])

      expect(service.call).to be(true)
      expect(user.reload.badge_achievements.where(badge: badge).count).to eq(1)
      expect(Rails.error).not_to have_received(:report)
    end

    it "reports an unsaved award when the badge was replaced mid-run" do
      allow(Rails.error).to receive(:report)
      stale_badge_id = badge.id
      badge.destroy!
      service = described_class.new(weeks: 4, historical: true)
      allow(service).to receive_messages(find_badge_id: stale_badge_id, qualifying_user_ids: [user.id])

      expect { service.call }.to raise_error(described_class::IncompleteError, /1 award\(s\) failed/)
      expect(user.reload.badge_achievements).to be_empty
      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(described_class::AwardNotSavedError), context: hash_including(user_id: user.id))
    end

    it "awards every qualifying user across multiple ID batches" do
      stub_const("#{described_class}::BATCH_SIZE", 1)
      others = [second_user, third_user]
      ([user] + others).each { |author| publish_rolling_streak(author) }

      described_class.call(weeks: 4)

      ([user] + others).each { |author| expect(author.reload.badges).to contain_exactly(badge) }
    end

    it "keeps going and does not raise on recurring runs when one award fails" do
      allow(Rails.error).to receive(:report)
      publish_rolling_streak(failing_user)
      publish_rolling_streak(user)
      fail_awards_for(failing_user)

      expect(described_class.call(weeks: 4)).to be(true)
      expect(user.reload.badges).to contain_exactly(badge)
      expect(failing_user.reload.badges).to be_empty
      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(ActiveRecord::ConnectionTimeoutError), context: hash_including(user_id: failing_user.id))
    end

    it "raises IncompleteError after finishing a historical run with failed awards" do
      allow(Rails.error).to receive(:report)
      publish_rolling_streak(failing_user)
      publish_rolling_streak(user)
      fail_awards_for(failing_user)

      expect { described_class.call(weeks: 4, historical: true) }
        .to raise_error(described_class::IncompleteError, /1 award\(s\) failed.*#{failing_user.id}/)
      expect(user.reload.badges).to contain_exactly(badge)
    end

    it "makes the backfill raise after attempting every threshold" do
      allow(Rails.error).to receive(:report)
      eight_week_badge = create(:badge, title: "8 Week Streak", slug: "8-week-streak")
      publish_rolling_streak(failing_user)
      publish_many(user, Array.new(8) { |i| ((i * 7) + 2).days.ago })
      fail_awards_for(failing_user)

      expect { described_class.backfill }.to raise_error(described_class::IncompleteError)
      expect(user.reload.badges).to contain_exactly(badge, eight_week_badge)
    end
  end

  context "with quality and moderation guards" do
    before_all { create(:badge, title: "4 Week Streak", slug: "4-week-streak") }

    it "counts only articles scored strictly above the minimum quality", :aggregate_failures do
      publish_many(user, [26, 19, 12].map { |days| days.days.ago })
      publish(user, 5.days.ago, score: described_class::MINIMUM_QUALITY)

      expect { described_class.call(weeks: 4) }.not_to change { user.reload.badges.size }

      publish(user, 4.days.ago, score: described_class::MINIMUM_QUALITY + 1)

      expect { described_class.call(weeks: 4) }.to change { user.reload.badges.size }.by(1)
    end

    it "excludes spam, suspended, and banished users while still awarding eligible users", :aggregate_failures do
      spammer = second_user.tap { |u| u.add_role(:spam) }
      suspended = third_user.tap { |u| u.add_role(:suspended) }
      banished = create(:user, username: "spam_#{SecureRandom.hex(4)}")

      [spammer, suspended, banished, user].each { |author| publish_rolling_streak(author) }

      described_class.call(weeks: 4)

      expect(spammer.reload.badges).to be_empty
      expect(suspended.reload.badges).to be_empty
      expect(banished.reload.badges).to be_empty
      expect(user.reload.badges.size).to eq(1)
    end
  end
end
