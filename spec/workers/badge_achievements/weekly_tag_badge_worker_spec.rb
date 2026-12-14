require "rails_helper"

RSpec.describe BadgeAchievements::WeeklyTagBadgeWorker, type: :worker do
  it "preserves the original cycle when a retry runs after the next Thursday tick", sidekiq: :fake do
    first_tick = Time.utc(2026, 12, 10, 11)
    badge = create(:badge)
    tag = create(:tag, badge: badge)
    worker = described_class.new

    Timecop.freeze(first_tick) do
      create(:article).update_columns(cached_tag_list: tag.name, score: 201, published_at: 1.hour.ago)
      create(:article).update_columns(cached_tag_list: tag.name, score: 150, published_at: 1.hour.ago)
      worker.perform(first_tick.to_f)
    end

    Timecop.freeze(first_tick + 1.week) do
      worker.perform(first_tick.to_f)
      expect(badge.badge_achievements.count).to eq(1)
      expect(Notifications::NewBadgeAchievementWorker.jobs.size).to eq(1)

      worker.perform(Time.current.to_f)
      expect(badge.badge_achievements.count).to eq(2)
    end
  end

  it "defaults to the current time when invoked without arguments" do
    first_tick = Time.utc(2026, 12, 10, 11)
    allow(Badges::AwardTag).to receive(:call)

    Timecop.freeze(first_tick) do
      described_class.new.perform
    end

    expect(Badges::AwardTag).to have_received(:call).with(enqueued_at: first_tick)
  end
end
