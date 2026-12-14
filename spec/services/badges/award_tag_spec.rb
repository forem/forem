require "rails_helper"

RSpec.describe Badges::AwardTag, type: :service do
  let(:user) { create(:user) }
  let(:second_user) { create(:user) }
  let(:third_user) { create(:user) }
  let(:article) { create(:article, user_id: user.id) }
  let(:second_article) { create(:article, user_id: second_user.id) }
  let(:third_article) { create(:article, user_id: third_user.id) }
  let(:badge) { create(:badge) }
  let(:tag) { create(:tag, badge_id: badge.id) }
  let(:first_tick) { Time.utc(2026, 12, 10, 11) }

  it "awards badge if qualifying article by score and tagged appropriately" do
    article.update_columns(cached_tag_list: tag.name, score: 101)
    described_class.call
    expect(user.badge_achievements.size).to eq(1)
    expect(user.badge_achievements.last.badge_id).to eq(badge.id)
  end

  it "renders html for message" do
    article.update_columns(cached_tag_list: tag.name, score: 101)
    described_class.call
    expect(user.badge_achievements.size).to eq(1)
    expect(user.badge_achievements.last.rewarding_context_message).to include("<a ")
    expect(user.badge_achievements.last.rewarding_context_message).to include(ApplicationConfig["APP_DOMAIN"])
    expect(user.badge_achievements.last.rewarding_context_message).to include(article.title)
    expect(user.badge_achievements.last.rewarding_context_message).to include(article.path)
  end

  it "does not award badge if qualifying article by score but not tagged appropriately" do
    article.update_columns(cached_tag_list: "differenttag", score: 101)
    described_class.call
    expect(user.badge_achievements.size).to eq(0)
  end

  it "does not award badge if qualifying article by score but not from past week" do
    article.update_columns(published_at: 8.days.ago, cached_tag_list: tag.name, score: 333)
    described_class.call
    expect(user.badge_achievements.size).to eq(0)
  end

  it "does not award badge if tagged appropriately but not published" do
    article.update_columns(cached_tag_list: tag.name, score: 101, published: false)
    described_class.call
    expect(user.badge_achievements.size).to eq(0)
  end

  it "excludes previous winners when a new Thursday cycle opens" do
    Timecop.freeze(first_tick) do
      article.update_columns(cached_tag_list: tag.name, score: 201, published_at: 1.hour.ago)
      second_article.update_columns(cached_tag_list: tag.name, score: 150, published_at: 1.hour.ago)
      described_class.call
    end

    Timecop.freeze(first_tick + 1.week - 1.second) { described_class.call }
    expect(badge.badge_achievements.pluck(:user_id)).to eq([user.id])

    Timecop.freeze(first_tick + 1.week) { described_class.call }
    expect(badge.badge_achievements.pluck(:user_id)).to contain_exactly(user.id, second_user.id)
  end

  it "awards a shared badge only once across tags, retries and catch-up ticks", sidekiq: :fake do
    Timecop.freeze(first_tick) do
      article.update_columns(cached_tag_list: tag.name, score: 201)
      other_tag = create(:tag, badge: badge)
      second_article.update_columns(cached_tag_list: other_tag.name, score: 150)

      described_class.call
      described_class.call
    end

    Timecop.freeze(first_tick + 6.hours) { described_class.call }
    Timecop.freeze(first_tick + 1.day) { described_class.call }

    expect(badge.badge_achievements.pluck(:user_id)).to eq([user.id])
    expect(Notifications::NewBadgeAchievementWorker.jobs.size).to eq(1)
  end

  it "leaves a badge available for catch-up if no article qualified on the first tick" do
    other_badge = create(:badge)
    other_tag = create(:tag, badge: other_badge)

    Timecop.freeze(first_tick) do
      article.update_columns(cached_tag_list: tag.name, score: 201)
      second_article.update_columns(cached_tag_list: tag.name, score: 150)
      third_article.update_columns(cached_tag_list: other_tag.name, score: 0)
      described_class.call
      expect(other_badge.reload.last_weekly_tag_award_on).to be_nil
    end

    Timecop.freeze(first_tick + 1.hour) do
      third_article.update_columns(score: 180)
      described_class.call
    end

    expect(badge.badge_achievements.pluck(:user_id)).to eq([user.id])
    expect(other_badge.badge_achievements.pluck(:user_id)).to eq([third_user.id])
  end

  it "remembers an award made before rollout even after the eight-hour window closes" do
    Timecop.freeze(first_tick) do
      create(:badge_achievement, user: user, badge: badge)
      second_article.update_columns(cached_tag_list: tag.name, score: 150)
    end

    Timecop.freeze(first_tick + 1.hour) { described_class.call }
    Timecop.freeze(first_tick + 1.day) { described_class.call }

    expect(badge.badge_achievements.pluck(:user_id)).to eq([user.id])
    expect(badge.reload.last_weekly_tag_award_on).to eq(first_tick.to_date)
  end

  it "does not block awarding when prior achievements are older than the recent award window" do
    Timecop.freeze(first_tick) do
      create(:badge_achievement, user: user, badge: badge, created_at: first_tick - 1.day)
      second_article.update_columns(cached_tag_list: tag.name, score: 150, published_at: first_tick - 1.day)

      described_class.call

      expect(second_user.reload.badge_achievements.where(badge: badge).size).to eq(1)
    end
  end

  it "detects recently awarded badges across multiple reverse-ID scan batches" do
    stub_const("Badges::AwardTag::RECENT_AWARD_BATCH_SIZE", 2)
    other_badge = create(:badge)

    Timecop.freeze(first_tick) do
      create(:badge_achievement, user: user, badge: badge, created_at: first_tick - 30.minutes)
      create(:badge_achievement, user: second_user, badge: other_badge, created_at: first_tick - 10.minutes)
      create(:badge_achievement, user: third_user, badge: other_badge, created_at: first_tick - 5.minutes)

      second_article.update_columns(cached_tag_list: tag.name, score: 150, published_at: first_tick - 1.day)

      described_class.call

      expect(second_user.reload.badge_achievements.where(badge: badge)).to be_empty
    end
  end

  context "with overlapping runs", sidekiq: :fake do
    self.use_transactional_tests = false

    let(:article) { create(:article, user: user, with_tags: false) }
    let(:second_article) { create(:article, user: second_user, with_tags: false) }

    after do
      user.destroy!
      second_user.destroy!
      tag.destroy!
      badge.destroy!
    end

    it "rechecks the award after the winning transaction commits on another connection" do
      article.update_columns(cached_tag_list: tag.name, score: 201)
      second_article.update_columns(cached_tag_list: tag.name, score: 150)
      connection_pid = Queue.new
      retry_thread = nil

      Badge.transaction do
        described_class.call
        retry_thread = Thread.new do
          Badge.connection_pool.with_connection do |connection|
            connection_pid << connection.raw_connection.backend_pid
            described_class.call
          end
        end

        # Keep the first award uncommitted until the second connection is waiting for its lock.
        Timeout.timeout(10) do
          pid = Integer(connection_pid.pop)
          sleep 0.01 until Badge.connection.select_value("SELECT pg_backend_pid() = ANY(pg_blocking_pids(#{pid}))")
        end
      end
      retry_thread.value

      expect(badge.badge_achievements.pluck(:user_id)).to eq([user.id])
      expect(Notifications::NewBadgeAchievementWorker.jobs.size).to eq(1)
    ensure
      retry_thread&.join(10) || retry_thread&.kill
    end
  end

  context "when award_tag_minimum_score setting is different than default" do
    it "awards badge if qualifying article by score and tagged appropriately" do
      allow(Settings::UserExperience).to receive(:award_tag_minimum_score).and_return(200)
      article.update_columns(cached_tag_list: tag.name, score: 201)
      described_class.call
      expect(user.badge_achievements.size).to eq(1)
      expect(user.badge_achievements.last.badge_id).to eq(badge.id)
    end
  end

  context "when award_tag_minimum_score is 100 and the article score is greater than it" do
    it "awards badge if qualifying article by score and tagged appropriately" do
      allow(Settings::UserExperience).to receive(:award_tag_minimum_score).and_return(100)
      article.update_columns(cached_tag_list: tag.name, score: 201)
      described_class.call
      expect(user.badge_achievements.size).to eq(1)
      expect(user.badge_achievements.last.badge_id).to eq(badge.id)
    end
  end
end
