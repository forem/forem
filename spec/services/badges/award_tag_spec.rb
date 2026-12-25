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
  let(:weekly_award_message) do
    format(
      Badges::AwardTag::MESSAGE_TEMPLATE,
      tag_name: tag.name,
      tag_url: URL.tag(tag),
      article_title: article.title,
      article_url: URL.article(article),
    )
  end

  def insert_user
    now = Time.current.utc
    token = SecureRandom.hex(6)
    username = "tag_award_user_#{token}"
    id = User.insert_all!(
      [{
        name: "Tag Award User #{token}",
        username: username,
        email: "#{username}@example.com",
        registered: true,
        created_at: now,
        updated_at: now
      }],
      returning: %i[id],
    ).rows.first.first
    User.find(id)
  end

  def insert_article(user_id:)
    now = Time.current.utc
    token = SecureRandom.hex(6)
    slug = "tag-award-article-#{token}"
    id = Article.insert_all!(
      [{
        user_id: user_id,
        title: "Tag Award Article #{token}",
        slug: slug,
        path: "/author/#{slug}",
        published: true,
        published_at: now,
        cached_tag_list: "",
        score: 0,
        created_at: now,
        updated_at: now
      }],
      returning: %i[id],
    ).rows.first.first
    Article.find(id)
  end

  def create(name, *traits, **options)
    return insert_user if name == :user && traits.empty? && options.empty?

    if name == :article && traits.empty? && (options.keys - %i[user user_id with_tags]).empty?
      author_id = options[:user_id] || options[:user]&.id
      return insert_article(user_id: author_id) if author_id
    end

    super
  end

  it "awards the badge and renders the HTML context message for a qualifying article", :aggregate_failures do
    article.update_columns(cached_tag_list: tag.name, score: 101)
    described_class.call
    expect(user.badge_achievements.size).to eq(1)
    achievement = user.badge_achievements.last
    expect(achievement.badge_id).to eq(badge.id)
    expect(achievement.rewarding_context_message).to include(
      "<a ", ApplicationConfig["APP_DOMAIN"], article.title, article.path
    )
  end

  it "does not award the badge for mistagged, stale, or unpublished articles", :aggregate_failures do
    article.update_columns(cached_tag_list: "differenttag", score: 101)
    described_class.call
    expect(user.badge_achievements.count).to eq(0)

    article.update_columns(published_at: 8.days.ago, cached_tag_list: tag.name, score: 333)
    described_class.call
    expect(user.badge_achievements.count).to eq(0)

    article.update_columns(published_at: 1.hour.ago, cached_tag_list: tag.name, score: 101, published: false)
    described_class.call
    expect(user.badge_achievements.count).to eq(0)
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

  it "remembers a genuine pre-rollout weekly award even after the eight-hour window closes" do
    Timecop.freeze(first_tick) do
      create(
        :badge_achievement,
        user: user,
        badge: badge,
        rewarding_context_message_markdown: weekly_award_message,
      )
      second_article.update_columns(cached_tag_list: tag.name, score: 150)
    end

    Timecop.freeze(first_tick + 1.hour) { described_class.call }
    Timecop.freeze(first_tick + 1.day) { described_class.call }

    expect(badge.badge_achievements.pluck(:user_id)).to eq([user.id])
    expect(badge.reload.last_weekly_tag_award_on).to eq(first_tick.to_date)
  end

  it "still adopts a pre-rollout weekly award when a Thursday job first runs after a long delay" do
    Timecop.freeze(first_tick) do
      create(
        :badge_achievement,
        user: user,
        badge: badge,
        rewarding_context_message_markdown: weekly_award_message,
      )
      second_article.update_columns(cached_tag_list: tag.name, score: 150, published_at: first_tick - 1.day)
    end

    Timecop.freeze(first_tick + 17.hours) do
      described_class.call(enqueued_at: first_tick + 1.hour)
    end

    expect(badge.badge_achievements.pluck(:user_id)).to eq([user.id])
    expect(badge.reload.last_weekly_tag_award_on).to eq(first_tick.to_date)
  end

  it "does not treat a manual retroactive grant before the cycle as this week's award" do
    Timecop.freeze(first_tick - 1.hour) do
      create(
        :badge_achievement,
        user: user,
        badge: badge,
        rewarding_context_message_markdown: "Congrats from the DEV Community team!",
      )
    end

    Timecop.freeze(first_tick) do
      second_article.update_columns(cached_tag_list: tag.name, score: 150, published_at: first_tick - 1.day)
      described_class.call

      expect(badge.badge_achievements.pluck(:user_id)).to contain_exactly(user.id, second_user.id)
      expect(badge.reload.last_weekly_tag_award_on).to eq(first_tick.to_date)
    end
  end

  it "does not treat a manual grant during the catch-up window as this week's award" do
    Timecop.freeze(first_tick + 30.minutes) do
      create(
        :badge_achievement,
        user: user,
        badge: badge,
        rewarding_context_message_markdown: "Manual retroactive grant for last week",
      )
    end

    Timecop.freeze(first_tick + 1.hour) do
      second_article.update_columns(cached_tag_list: tag.name, score: 150, published_at: first_tick - 1.day)
      described_class.call

      expect(badge.badge_achievements.pluck(:user_id)).to contain_exactly(user.id, second_user.id)
      expect(badge.reload.last_weekly_tag_award_on).to eq(first_tick.to_date)
    end
  end

  it "does not block awarding when prior weekly achievements are before the current cycle" do
    Timecop.freeze(first_tick - 30.minutes) do
      create(
        :badge_achievement,
        user: user,
        badge: badge,
        rewarding_context_message_markdown: weekly_award_message,
      )
    end

    Timecop.freeze(first_tick) do
      second_article.update_columns(cached_tag_list: tag.name, score: 150, published_at: first_tick - 1.day)

      described_class.call

      expect(second_user.reload.badge_achievements.where(badge: badge).size).to eq(1)
    end
  end

  it "detects recently awarded weekly badges across multiple reverse-ID scan batches" do
    stub_const("Badges::AwardTag::RECENT_AWARD_BATCH_SIZE", 2)
    other_badge = create(:badge)

    Timecop.freeze(first_tick + 1.hour) do
      create(
        :badge_achievement,
        user: user,
        badge: badge,
        created_at: first_tick + 5.minutes,
        rewarding_context_message_markdown: weekly_award_message,
      )
      create(:badge_achievement, user: second_user, badge: other_badge, created_at: first_tick + 20.minutes)
      create(:badge_achievement, user: third_user, badge: other_badge, created_at: first_tick + 40.minutes)

      second_article.update_columns(cached_tag_list: tag.name, score: 150, published_at: first_tick - 1.day)

      described_class.call

      expect(second_user.reload.badge_achievements.where(badge: badge)).to be_empty
      expect(badge.reload.last_weekly_tag_award_on).to eq(first_tick.to_date)
    end
  end

  context "with overlapping runs", sidekiq: :fake do
    include DatabaseLockHelpers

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
      retry_thread = nil

      Badge.transaction do
        described_class.call
        retry_thread = start_blocked_query { described_class.call }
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
