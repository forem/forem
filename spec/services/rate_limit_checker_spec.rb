require "rails_helper"

RSpec.describe RateLimitChecker, type: :service do
  let(:user) { build_stubbed(:user, profile_image: nil) }
  let(:article) { create(:article, user: user) }
  let(:rate_limit_checker) { described_class.new(user) }

  def create(name, *traits, **options)
    case name
    when :user
      return super(:user, :without_profile, *traits, profile_image: nil, **options)
    when :article
      options = { with_tags: false, with_main_image: false }.merge(options)
    when :published_article
      options = { tag_list: "" }.merge(options)
    end

    super
  end

  def cache_key(action)
    rate_limit_checker.__send__(:limit_cache_key, action)
  end

  describe "#limit_by_action" do
    it "returns false for invalid action" do
      expect(rate_limit_checker.limit_by_action("random-nothing")).to be(false)
    end

    it "limits action by ip_address if present" do
      action = described_class::ACTION_LIMITERS.keys.first
      limiter = described_class.new(build(:user, ip_address: "1.1.1.1", profile_image: nil))
      expect { limiter.limit_by_action(action) }.not_to raise_error
    end

    it "raises an error if no unique component is present for a cache key" do
      action = described_class::ACTION_LIMITERS.keys.first
      limiter = described_class.new(build(:user, profile_image: nil))
      expect { limiter.limit_by_action(action) }
        .to raise_error("Invalid Cache Key: no unique component present")
    end

    # We check the excepted limits against the database, rather than our cache.
    it "checks all cache-backed ACTION_LIMITERS when the limit is reached and not reached", :aggregate_failures do
      cache_backed_actions = described_class::ACTION_LIMITERS.except(
        :published_article_creation,
        :published_article_antispam_creation,
        :comment_creation,
        :comment_antispam_creation,
        :mention_creation,
        :mention_antispam_creation,
      )

      cache_backed_actions.each_key do |action|
        limit = Settings::RateLimit.public_send(action)

        allow(Rails.cache).to receive(:read).with(cache_key(action), raw: true).and_return(limit + 1)
        expect(rate_limit_checker.limit_by_action(action)).to be(true), "expected #{action} to be limited"

        allow(Rails.cache).to receive(:read).with(cache_key(action), raw: true).and_return(limit)
        expect(rate_limit_checker.limit_by_action(action)).to be(false), "expected #{action} not to be limited"
      end
    end

    context "when filing flag appeals" do
      it "limits with Settings::RateLimit.flag_appeal_creation and a five minute retry window" do
        allow(Settings::RateLimit).to receive(:flag_appeal_creation).and_return(3)
        allow(Rails.cache).to receive(:read).with(cache_key(:flag_appeal_creation), raw: true).and_return(4)

        expect(described_class::ACTION_LIMITERS.dig(:flag_appeal_creation, :retry_after)).to eq(300)
        expect(rate_limit_checker.limit_by_action(:flag_appeal_creation)).to be(true)
        expect { rate_limit_checker.check_limit!(:flag_appeal_creation) }
          .to raise_error(described_class::LimitReached) { |error| expect(error.retry_after).to eq(300) }
      end

      it "defaults to 3 appeals per window" do
        expect(Settings::RateLimit.flag_appeal_creation).to eq(3)
      end
    end

    context "when creating comments" do
      let(:user) { create(:user) }

      before do
        allow(Settings::RateLimit).to receive(:comment_creation).and_return(0)
      end

      it "enforces comment_creation only once the limit is exceeded", :aggregate_failures do
        expect(rate_limit_checker.limit_by_action("comment_creation")).to be(false)

        create(:comment, user_id: user.id, commentable: article)
        expect(rate_limit_checker.limit_by_action("comment_creation")).to be(true)
      end
    end

    context "when creating published articles" do
      let(:user) { create(:user) }

      it "enforces published_article_creation and antispam limits only once exceeded", :aggregate_failures do
        allow(Settings::RateLimit).to receive_messages(
          published_article_creation: 0,
          published_article_antispam_creation: 0,
        )

        expect(rate_limit_checker.limit_by_action("published_article_creation")).to be(false)
        expect(rate_limit_checker.limit_by_action("published_article_antispam_creation")).to be(false)

        create(:article, user_id: user.id, published: true)
        expect(rate_limit_checker.limit_by_action("published_article_creation")).to be(true)
        expect(rate_limit_checker.limit_by_action("published_article_antispam_creation")).to be(true)
      end
    end

    it "returns true if a user has followed more than <daily_limit> accounts today" do
      allow(rate_limit_checker)
        .to receive(:user_today_follow_count)
        .and_return(Settings::RateLimit.follow_count_daily + 1)

      expect(rate_limit_checker.limit_by_action("follow_account")).to be(true)
    end

    it "returns false if a user's following_users_count is less than <daily_limit>" do
      allow(user)
        .to receive(:following_users_count)
        .and_return(Settings::RateLimit.follow_count_daily - 1)

      expect(rate_limit_checker.limit_by_action("follow_account")).to be(false)
    end

    it "returns false if a user has followed less than <daily_limit> accounts today" do
      allow(rate_limit_checker)
        .to receive(:user_today_follow_count)
        .and_return(Settings::RateLimit.follow_count_daily)

      expect(rate_limit_checker.limit_by_action("follow_account")).to be(false)
    end

    it "logs a rate limit hit to datadog" do
      allow(Rails.cache)
        .to receive(:read).with("#{user.id}_organization_creation", raw: true)
        .and_return(Settings::RateLimit.organization_creation + 1)
      allow(ForemStatsClient).to receive(:increment)
      described_class.new(user).limit_by_action("organization_creation")

      expect(ForemStatsClient).to have_received(:increment).with(
        "rate_limit.limit_reached",
        tags: ["user:#{user.id}", "action:organization_creation"],
      )
    end

    it "returns false if running in end to end tests even if the limit is reached" do
      allow(ApplicationConfig).to receive(:[]).with("E2E").and_return("true")
      allow(rate_limit_checker)
        .to receive(:user_today_follow_count)
        .and_return(Settings::RateLimit.follow_count_daily + 1)

      expect(rate_limit_checker.limit_by_action("follow_account")).to be(false)
    end
  end

  describe "#check_limit!" do
    it "returns nil if limit_by_action is false" do
      allow(rate_limit_checker).to receive(:limit_by_action).and_return(false)
      expect(rate_limit_checker.check_limit!(:image_upload)).to be_nil
    end

    it "raises an error if limit_by_action is true" do
      allow(rate_limit_checker).to receive(:limit_by_action).and_return(true)
      expect { rate_limit_checker.check_limit!(:image_upload) }.to raise_error(described_class::LimitReached)
    end

    it "raises LimitReached with retry_after for comment_creation" do
      allow(rate_limit_checker).to receive(:limit_by_action).with(:comment_creation).and_return(true)
      expect { rate_limit_checker.check_limit!(:comment_creation) }
        .to raise_error(described_class::LimitReached) { |error| expect(error.retry_after).to eq(30) }
    end

    it "returns nil if running in end to end tests" do
      allow(ApplicationConfig).to receive(:[]).with("E2E").and_return("true")

      expect(rate_limit_checker.check_limit!(:image_upload)).to be_nil
    end

    it "raises LimitReached for an action without a retry_after entry" do
      allow(rate_limit_checker).to receive(:limit_by_action).and_return(true)

      expect { rate_limit_checker.check_limit!(:comment_creation) }.to raise_error(described_class::LimitReached)
    end
  end

  describe "configurable creation windows" do
    let(:two_minutes_ago) { 2.minutes.ago }

    it "defaults to the previous hard coded windows" do
      expect(
        {
          comment_creation: Settings::RateLimit.comment_creation_window_seconds,
          comment_antispam_creation: Settings::RateLimit.comment_antispam_creation_window_seconds,
          published_article_creation: Settings::RateLimit.published_article_creation_window_seconds,
          published_article_antispam_creation: Settings::RateLimit.published_article_antispam_creation_window_seconds
        },
      ).to eq(
        comment_creation: 30,
        comment_antispam_creation: 300,
        published_article_creation: 30,
        published_article_antispam_creation: 300,
      )
    end

    describe "comment_creation and comment_antispam_creation" do
      it "respects default and configured windows when counting comments", :aggregate_failures do
        persisted_user = create(:user)
        persisted_article = create(:article, user: persisted_user)
        checker = described_class.new(persisted_user)
        allow(Settings::RateLimit).to receive_messages(comment_creation: 0, comment_antispam_creation: 0)
        create(:comment, user_id: persisted_user.id, commentable: persisted_article, created_at: two_minutes_ago)

        expect(checker.limit_by_action(:comment_creation)).to be(false)
        expect(checker.limit_by_action(:comment_antispam_creation)).to be(true)

        allow(Settings::RateLimit).to receive_messages(
          comment_creation_window_seconds: 600,
          comment_antispam_creation_window_seconds: 60,
        )
        expect(checker.limit_by_action(:comment_creation)).to be(true)
        expect(checker.limit_by_action(:comment_antispam_creation)).to be(false)
      end

      it "reports the configured window as the retry time" do
        allow(Settings::RateLimit).to receive(:comment_creation_window_seconds).and_return(600)
        allow(rate_limit_checker).to receive(:limit_by_action).with(:comment_creation).and_return(true)

        expect { rate_limit_checker.check_limit!(:comment_creation) }
          .to raise_error(described_class::LimitReached) { |error| expect(error.retry_after).to eq(600) }
      end
    end

    describe "published_article_creation and published_article_antispam_creation" do
      it "respects default and configured windows when counting articles", :aggregate_failures do
        persisted_user = create(:user)
        checker = described_class.new(persisted_user)
        allow(Settings::RateLimit).to receive_messages(
          published_article_creation: 0,
          published_article_antispam_creation: 0,
        )
        create(:article, user_id: persisted_user.id, published: true, created_at: two_minutes_ago)

        expect(checker.limit_by_action(:published_article_creation)).to be(false)
        expect(checker.limit_by_action(:published_article_antispam_creation)).to be(true)

        allow(Settings::RateLimit).to receive_messages(
          published_article_creation_window_seconds: 600,
          published_article_antispam_creation_window_seconds: 60,
        )
        expect(checker.limit_by_action(:published_article_creation)).to be(true)
        expect(checker.limit_by_action(:published_article_antispam_creation)).to be(false)
      end

      it "reports the configured window as the retry time" do
        allow(Settings::RateLimit).to receive(:published_article_antispam_creation_window_seconds).and_return(900)
        allow(rate_limit_checker).to receive(:limit_by_action)
          .with(:published_article_antispam_creation).and_return(true)

        expect { rate_limit_checker.check_limit!(:published_article_antispam_creation) }
          .to raise_error(described_class::LimitReached) { |error| expect(error.retry_after).to eq(900) }
      end
    end

    it "rejects a window of zero seconds" do
      setting = Settings::RateLimit.new(var: "comment_creation_window_seconds", value: 0)

      expect(setting).not_to be_valid
    end
  end

  describe "#track_limit_by_action" do
    it "increments cache for action with retry as expiration" do
      allow(Rails.cache).to receive(:increment)
      action = :image_upload
      rate_limit_checker.track_limit_by_action(action)

      key = "#{user.id}_#{action}"
      expires_in = described_class::ACTION_LIMITERS.dig(action, :retry_after)
      expect(Rails.cache).to have_received(:increment).with(key, 1, expires_in: expires_in, raw: true)
    end
  end

  describe "#consume!" do
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }

    before { allow(Rails).to receive(:cache).and_return(cache) }

    it "allows exactly the configured number of attempts per window" do
      allow(Settings::RateLimit).to receive(:api_image_upload).and_return(2)

      2.times { expect(rate_limit_checker.consume!(:api_image_upload)).to be_nil }
      expect { rate_limit_checker.consume!(:api_image_upload) }
        .to raise_error(described_class::LimitReached)
    end

    it "blocks every attempt when the limit is 0" do
      allow(Settings::RateLimit).to receive(:api_ai_image_generation).and_return(0)

      expect { rate_limit_checker.consume!(:api_ai_image_generation) }
        .to raise_error(described_class::LimitReached)
    end

    it "still blocks every attempt when the limit is 0 and cache increment returns nil" do
      allow(Settings::RateLimit).to receive(:api_feedback_message_resolution).and_return(0)
      allow(cache).to receive(:increment).and_return(nil)

      expect { rate_limit_checker.consume!(:api_feedback_message_resolution) }
        .to raise_error(described_class::LimitReached)
    end

    it "tracks api_user_spam_marking against its configured limit and window" do
      allow(Settings::RateLimit).to receive_messages(api_user_spam_marking: 1,
                                                     api_user_spam_marking_window_seconds: 1800)
      rate_limit_checker.consume!(:api_user_spam_marking)

      expect { rate_limit_checker.consume!(:api_user_spam_marking) }
        .to raise_error(described_class::LimitReached) do |error|
          expect(error.retry_after).to eq(1800)
        end
    end

    it "uses the configured window for the cache expiry and retry_after" do
      allow(Settings::RateLimit).to receive_messages(api_ai_image_generation: 0,
                                                     api_ai_image_generation_window_seconds: 7200)
      allow(cache).to receive(:increment).and_call_original

      expect { rate_limit_checker.consume!(:api_ai_image_generation) }
        .to raise_error(described_class::LimitReached) { |error| expect(error.retry_after).to eq(7200) }
      expect(cache).to have_received(:increment)
        .with(cache_key(:api_ai_image_generation), 1, expires_in: 7200.seconds, raw: true)
    end

    it "tracks limits separately per action" do
      allow(Settings::RateLimit).to receive_messages(api_image_upload: 1, api_ai_image_generation: 1)

      rate_limit_checker.consume!(:api_image_upload)
      expect(rate_limit_checker.consume!(:api_ai_image_generation)).to be_nil
    end

    it "does nothing when running in end to end tests" do
      allow(ApplicationConfig).to receive(:[]).with("E2E").and_return("true")
      allow(Settings::RateLimit).to receive(:api_image_upload).and_return(0)

      expect(rate_limit_checker.consume!(:api_image_upload)).to be_nil
    end
  end

  describe "#limit_by_email_recipient_address" do
    before do
      allow(Settings::RateLimit).to receive(:email_recipient).and_return(1)
    end

    it "returns true if too many emails are sent to the same recipient" do
      2.times { EmailMessage.create(to: user.email, sent_at: Time.current) }
      expect(described_class.new.limit_by_email_recipient_address(user.email)).to be(true)
    end

    it "returns false if we are below the message limit for this recipient" do
      expect(described_class.new.limit_by_email_recipient_address(user.email)).to be(false)
    end
  end

  describe "trust-tiered mention rate limits" do
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(cache)
    end

    it "applies strict per-post and hourly limits to brand-new or 0-badge users" do
      new_user = build_stubbed(:user, profile_image: nil, created_at: 1.hour.ago, badge_achievements_count: 0)
      checker = described_class.new(new_user)

      expect(checker.untrusted_mentioner?).to be(true)
      expect(checker.max_mentions_per_post).to eq(Settings::RateLimit.mention_antispam_creation)
      expect(checker.hourly_mention_limit).to eq(Settings::RateLimit.mention_antispam_hourly_limit)
    end

    it "applies intermediate per-post and hourly limits to low-trust users (1-3 badges, not new)" do
      low_trust = build_stubbed(:user, profile_image: nil, created_at: 10.days.ago, badge_achievements_count: 2)
      checker = described_class.new(low_trust)

      expect(checker.low_trust_mentioner?).to be(true)
      expect(checker.max_mentions_per_post).to eq(3)
      expect(checker.hourly_mention_limit).to eq(Settings::RateLimit.mention_antispam_hourly_limit * 2)
    end

    it "applies standard limits to established users (4-6 badges, not new)" do
      established = build_stubbed(:user, profile_image: nil, created_at: 10.days.ago, badge_achievements_count: 4)
      checker = described_class.new(established)

      expect(checker.established_mentioner?).to be(true)
      expect(checker.max_mentions_per_post).to eq(Settings::RateLimit.mention_creation)
      expect(checker.hourly_mention_limit).to eq(Settings::RateLimit.mention_hourly_limit)
    end

    it "applies generous hourly limits to trusted users" do
      trusted = create(:user, :trusted, created_at: 10.days.ago)
      checker = described_class.new(trusted)

      expect(checker.trusted_mentioner?).to be(true)
      expect(checker.max_mentions_per_post).to eq(Settings::RateLimit.mention_creation)
      expect(checker.hourly_mention_limit).to eq(Settings::RateLimit.mention_hourly_limit * 3)
    end

    it "tracks hourly mentions and flags when the user's hourly mention limit is exceeded" do
      new_user = create(:user, created_at: 1.hour.ago, badge_achievements_count: 0)
      checker = described_class.new(new_user)
      allow(ForemStatsClient).to receive(:increment)

      checker.track_mentions(3)
      expect(checker.mention_rate_limit_reached?(new_mentions_count: 1)).to be(false)
      expect(checker.mention_rate_limit_reached?(new_mentions_count: 2)).to be(true)
      expect(ForemStatsClient).to have_received(:increment).with(
        "rate_limit.limit_reached",
        tags: ["user:#{new_user.id}", "action:mention_antispam_creation"],
      )
    end

    it "preserves cached mentions from other content while excluding only the current persisted record" do
      new_user = create(:user, created_at: 1.hour.ago, badge_achievements_count: 0)
      old_article_a = create(:published_article, user: new_user)
      old_article_b = create(:published_article, user: new_user)
      old_article_a.update_column(:published_at, 2.days.ago)
      old_article_b.update_column(:published_at, 3.days.ago)
      checker = described_class.new(new_user)

      checker.track_mentions(3, notifiable: old_article_a)

      expect(checker.recent_mention_count(exclude_notifiable: old_article_a)).to eq(0)
      expect(checker.recent_mention_count(exclude_notifiable: old_article_b)).to eq(3)
      expect(checker.mention_rate_limit_reached?(new_mentions_count: 2, exclude_notifiable: old_article_b)).to be(true)
      expect(checker.mention_rate_limit_reached?(new_mentions_count: 3, exclude_notifiable: old_article_a)).to be(false)
    end

    it "atomically reserves mention capacity and releases it when rolled back" do
      new_user = create(:user, created_at: 1.hour.ago, badge_achievements_count: 0)
      checker = described_class.new(new_user)

      reservation = checker.reserve_mentions!(new_mentions_count: 3)
      expect(reservation).to include(delta: 3, count: 3)
      expect(checker.reserve_mentions!(new_mentions_count: 2)).to be_nil

      checker.release_mentions(reservation)
      expect(checker.recent_mention_count).to eq(0)
      expect(checker.reserve_mentions!(new_mentions_count: 2)).to include(delta: 2, count: 2)
    end

    it "counts recent persisted mentions across comments and articles with UNION ALL and excludes the target" do
      new_user = create(:user, created_at: 30.minutes.ago, badge_achievements_count: 0)
      mentioned_a = create(:user)
      mentioned_b = create(:user)
      article = create(:published_article, user: new_user)
      unpublished = create(:article, user: new_user, published: false)
      comment = create(:comment, user: new_user, commentable: article)
      other_comment = create(:comment, user: mentioned_a, commentable: article)

      create(:mention, user: mentioned_a, mentionable: article, created_at: 10.minutes.ago)
      create(:mention, user: mentioned_a, mentionable: comment, created_at: 10.minutes.ago)
      create(:mention, user: mentioned_b, mentionable: comment, created_at: 2.hours.ago)
      create(:mention, user: mentioned_b, mentionable: unpublished, created_at: 10.minutes.ago)
      create(:mention, user: mentioned_b, mentionable: other_comment, created_at: 10.minutes.ago)

      checker = described_class.new(new_user)

      expect(checker.recent_mention_count).to eq(2)
      expect(checker.recent_mention_count(exclude_notifiable: article)).to eq(1)
      expect(checker.recent_mention_count(exclude_notifiable: comment)).to eq(1)
    end
  end
end
