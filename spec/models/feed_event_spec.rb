require "rails_helper"

RSpec.describe FeedEvent do
  let(:reaction_multiplier) { FeedEvent::REACTION_SCORE_MULTIPLIER }
  let(:comment_multiplier)  { FeedEvent::COMMENT_SCORE_MULTIPLIER }
  let(:valid_categories)    { %w[impression click reaction comment extended_pageview] }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if %i[user article].include?(name)

    super
  end

  describe "validations" do
    it { is_expected.to belong_to(:article).optional }
    it { is_expected.to validate_numericality_of(:article_id).only_integer }
    it { is_expected.to belong_to(:user).optional }
    it { is_expected.to validate_numericality_of(:user_id).only_integer.allow_nil }
    it { is_expected.to define_enum_for(:category).with_values(valid_categories) }
    it { is_expected.to validate_numericality_of(:article_position).only_integer.is_greater_than(0) }
    it { is_expected.to validate_inclusion_of(:context_type).in_array(%w[home search tag email]) }
  end

  describe ".record_journey_for" do
    subject(:record_journey) { described_class.record_journey_for(user, article: article, category: category) }

    let(:article)  { create(:article, user: user) }
    let(:user)     { create(:user) }
    let(:category) { :reaction }

    context "when the user's last click was on the specified article" do
      let!(:click) do
        create(:feed_event, user: user, article: article, category: :click, article_position: 2, context_type: "home")
      end

      it "creates a new feed event with attributes copied from the click" do
        expect { record_journey }.to change(described_class, :count).by(1)
        last_event = user.feed_events.last
        expect(last_event.category).to eq("reaction")
        expect(last_event.article_id).to eq(article.id)
        expect(last_event.user_id).to eq(user.id)
        expect(last_event.context_type).to eq(click.context_type)
        expect(last_event.article_position).to eq(click.article_position)
      end
    end

    context "when there are no feed events for the specified article" do
      it "does not create a new feed event" do
        expect { record_journey }.not_to change(described_class, :count)
        expect(user.feed_events).to be_empty
      end
    end

    context "when the last click is not on the specified article" do
      let!(:click)       { create(:feed_event, user: user, article: article, category: :click) }
      let!(:other_click) { create(:feed_event, user: user, article: create(:article, user: user), category: :click) }

      it "does not create a new feed event" do
        expect { record_journey }.not_to change(described_class, :count)
        expect(user.feed_events).to contain_exactly(click, other_click)
      end
    end

    context "when the user has never clicked the specified article" do
      let!(:other_click) { create(:feed_event, user: user, article: create(:article, user: user), category: :click) }

      it "does not create a new feed event or look up the latest click" do
        article
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { record_journey }

        expect(queries.grep(/FROM "feed_events".*ORDER BY/m)).to be_empty
        expect(user.feed_events).to contain_exactly(other_click)
      end
    end

    context "when the interaction type is not one of reaction, comment, or extended_pageview" do
      let(:category) { :impression }
      let!(:click)   { create(:feed_event, user: user, article: article, category: :click) }

      it "does not create a new feed event" do
        expect { record_journey }.not_to change(described_class, :count)
        expect(user.feed_events).to contain_exactly(click)
      end
    end
  end

  describe "after_create_commit .record_field_test_event" do
    let(:goal) { AbExperiment::GoalConversionHandler::USER_CREATES_EMAIL_FEED_EVENT_GOAL }

    before do
      allow(Users::RecordFieldTestEventWorker).to receive(:perform_async)
      # Current behavior: if experiments are present the worker is enqueued regardless of event type, user, or context.
      allow(FieldTest).to receive(:config).and_return({ "experiments" => { "some_experiment" => true } })
    end

    context "when experiments config is nil" do
      before { allow(FieldTest).to receive(:config).and_return({ "experiments" => nil }) }

      it "does not record a field test event" do
        user = create(:user)
        create(:feed_event, user: user, article: create(:article, user: user), category: "click", context_type: "email")
        expect(Users::RecordFieldTestEventWorker).not_to have_received(:perform_async)
      end
    end
  end

  describe "after_save .update_article_counters_and_scores" do
    let(:article) do
      create(:article, user: user1, feed_success_score: 0.0, feed_impressions_count: 0, feed_clicks_count: 0)
    end
    let(:user1)   { create(:user) }
    let(:user2)   { create(:user) }

    before do
      # Bypass throttling so that the update block runs immediately.
      allow(ThrottledCall).to receive(:perform).and_yield
    end

    context "when feed events exist for the article" do
      it "updates the article counters and computes the score based on distinct impression users" do
        create(:feed_event, category: "impression", article: article, user: user1, article_position: 1)
        create(:feed_event, category: "click", article: article, user: user1, article_position: 1)
        create(:feed_event, category: "reaction", article: article, user: user1, article_position: 1)
        create(:feed_event, category: "comment", article: article, user: user2, article_position: 1)
        create(:feed_event, category: "impression", article: article, user: user2, article_position: 1)

        article.reload
        # (click (1) + reaction (reaction_multiplier) + comment (comment_multiplier)) / 2 distinct impression users.
        expected_score = (1 + reaction_multiplier + comment_multiplier).to_f / 2.0
        expect(article.feed_success_score).to eq(expected_score)
        expect(article.feed_impressions_count).to eq(2)
        expect(article.feed_clicks_count).to eq(1)
      end
    end

    context "when some events have no user" do
      it "counts anonymous events as one distinct user, as before" do
        create_list(:feed_event, 2, category: "impression", article: article, user: nil, article_position: 1)
        create(:feed_event, category: "impression", article: article, user: user1, article_position: 1)
        create_list(:feed_event, 2, category: "click", article: article, user: nil, article_position: 1)

        article.reload
        # Distinct impression users: nil and user1; distinct click users: nil.
        expect(article.feed_success_score).to eq(1 / 2.0)
        expect(article.feed_impressions_count).to eq(3)
        expect(article.feed_clicks_count).to eq(2)
      end
    end

    context "when computing the counters" do
      it "reads the article's feed events in a single query" do
        create(:feed_event, category: "impression", article: article, user: user1, article_position: 1)
        create(:feed_event, category: "click", article: article, user: user2, article_position: 1)

        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.update_single_article_counters(article.id)
        end

        expect(queries.grep(/FROM "feed_events"/).size).to eq(1)
        expect(article.reload.feed_success_score).to eq(1.0)
      end
    end

    context "when article_id is nil" do
      it "does not call update_single_article_counters" do
        # Instead of saving (which would hit the not-null constraint), call the callback method directly
        feed_event = build_stubbed(:feed_event, article: nil, user: nil)
        # Stub the article_id to simulate a nil value
        allow(feed_event).to receive(:article_id).and_return(nil)
        allow(described_class).to receive(:update_single_article_counters)
        feed_event.__send__(:update_article_counters_and_scores)
        expect(described_class).not_to have_received(:update_single_article_counters)
      end
    end

    context "when only impression events occur" do
      it "updates only the impressions count" do
        expect do
          create(:feed_event, category: "impression", article: article, user: user1, article_position: 1)
        end.to change { article.reload.feed_impressions_count }.from(0).to(1)
          .and not_change { article.reload.feed_success_score }
          .and not_change { article.reload.feed_clicks_count }
      end
    end

    context "when only one type of event occurs (reaction)" do
      it "sets the score based solely on the reaction multiplier" do
        create(:feed_event, category: "reaction", article: article, user: user1, article_position: 1)
        create(:feed_event, category: "impression", article: article, user: user1, article_position: 1)
        article.reload
        expect(article.feed_success_score).to eq(reaction_multiplier)
        expect(article.feed_impressions_count).to eq(1)
        expect(article.feed_clicks_count).to eq(0)
      end
    end

    context "when events from the same user occur multiple times" do
      it "counts duplicates for totals but uses distinct users for scoring" do
        base = { article_id: article.id, article_position: 1, context_type: "home" }
        described_class.insert_all(
          Array.new(2) { base.merge(category: :impression, user_id: user1.id) } +
          Array.new(4) { base.merge(category: :click, user_id: user1.id) } +
          Array.new(3) { base.merge(category: :reaction, user_id: user2.id) } +
          Array.new(2) { base.merge(category: :comment, user_id: user2.id) } +
          Array.new(3) { base.merge(category: :extended_pageview, user_id: user2.id) },
        )
        create(:feed_event, category: "impression", article: article, user: user2, article_position: 1)

        article.reload
        # Distinct impression users: user1 and user2.
        expected_score = (1 + 1 + reaction_multiplier + comment_multiplier).to_f / 2.0
        expect(article.feed_success_score).to eq(expected_score)
        expect(article.feed_clicks_count).to eq(4)
        expect(article.feed_impressions_count).to eq(3)
      end
    end
  end

  describe ".bulk_update_counters_by_article_id" do
    let(:user1) { create(:user) }
    let(:user2) { create(:user) }
    let(:article1) do
      create(:article, user: user1, feed_success_score: 0.0, feed_impressions_count: 0, feed_clicks_count: 0)
    end
    let(:article2) do
      create(:article, user: user1, feed_success_score: 0.0, feed_impressions_count: 0, feed_clicks_count: 0)
    end

    before do
      allow(ThrottledCall).to receive(:perform).and_yield
    end

    context "when events exist for the articles" do
      before do
        base1 = { article_id: article1.id, article_position: 1, context_type: "home" }
        base2 = { article_id: article2.id, article_position: 1, context_type: "home" }
        described_class.insert_all(
          [
            base1.merge(category: :impression, user_id: user1.id),
            base1.merge(category: :impression, user_id: user2.id),
            base1.merge(category: :impression, user_id: user2.id),
            base1.merge(category: :click, user_id: user1.id),
            base1.merge(category: :reaction, user_id: user1.id),
            base1.merge(category: :comment, user_id: user2.id),
            base1.merge(category: :extended_pageview, user_id: user2.id),
            base2.merge(category: :impression, user_id: user2.id),
            base2.merge(category: :click, user_id: user1.id),
            base2.merge(category: :reaction, user_id: user2.id),
          ],
        )
      end

      it "updates counters and scores for multiple articles" do
        described_class.bulk_update_counters_by_article_id([article1.id, article2.id])
        article1.reload
        article2.reload

        expected_score_article1 = (1 + 1 + reaction_multiplier + comment_multiplier).to_f / 2.0
        expected_score_article2 = (1 + reaction_multiplier).to_f / 1.0

        expect(article1.feed_success_score).to eq(expected_score_article1)
        expect(article1.feed_impressions_count).to eq(3)
        expect(article1.feed_clicks_count).to eq(1)

        expect(article2.feed_success_score).to eq(expected_score_article2)
        expect(article2.feed_impressions_count).to eq(1)
        expect(article2.feed_clicks_count).to eq(1)
      end
    end

    context "when no impression events exist for the articles" do
      before do
        base2 = { article_id: article2.id, article_position: 1, context_type: "home" }
        described_class.insert_all(
          [
            base2.merge(category: :click, user_id: user1.id),
            base2.merge(category: :reaction, user_id: user2.id),
            base2.merge(category: :comment, user_id: user2.id),
          ],
        )
      end

      it "leaves counters as zero" do
        described_class.bulk_update_counters_by_article_id([article1.id, article2.id])
        article1.reload
        article2.reload

        expect(article1.feed_success_score).to eq(0.0)
        expect(article1.feed_impressions_count).to eq(0)
        expect(article1.feed_clicks_count).to eq(0)

        expect(article2.feed_success_score).to eq(0.0)
        expect(article2.feed_impressions_count).to eq(0)
        expect(article2.feed_clicks_count).to eq(0)
      end
    end
  end

  describe ".article_freshness_multiplier" do
    before do
      allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(10)
    end

    it "returns 1.5 for articles published within 12 hours of the event" do
      event_time = Time.current
      expect(described_class.article_freshness_multiplier(event_time - 1.hour, event_time)).to eq(1.5)
      expect(described_class.article_freshness_multiplier(event_time - 12.hours, event_time)).to eq(1.5)
    end

    it "decays hyperbolically between 12 hours and feed_lookback_days" do
      event_time = Time.current
      mid_age_multiplier = described_class.article_freshness_multiplier(event_time - 3.days, event_time)
      older_age_multiplier = described_class.article_freshness_multiplier(event_time - 7.days, event_time)

      expect(mid_age_multiplier).to be < 1.5
      expect(mid_age_multiplier).to be > older_age_multiplier
      expect(older_age_multiplier).to be > 1.0
    end

    it "returns 1.0 for articles at or beyond feed_lookback_days" do
      event_time = Time.current
      expect(described_class.article_freshness_multiplier(event_time - 10.days, event_time)).to eq(1.0)
      expect(described_class.article_freshness_multiplier(event_time - 20.days, event_time)).to eq(1.0)
    end

    it "respects custom Settings::UserExperience.feed_lookback_days" do
      allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(5)
      event_time = Time.current

      expect(described_class.article_freshness_multiplier(event_time - 5.days, event_time)).to eq(1.0)
      expect(
        described_class.article_freshness_multiplier(event_time - 2.days, event_time),
      ).to be_between(1.0, 1.5).exclusive
    end

    it "falls back to Subforem.cached_default_id when RequestStore subforem keys are nil" do
      default_subforem = create(:subforem, domain: "default.forem.test")
      RequestStore.store[:subforem_id] = nil
      RequestStore.store[:default_subforem_id] = nil
      allow(Subforem).to receive(:cached_default_id).and_return(default_subforem.id)
      allow(Settings::UserExperience).to receive(:feed_lookback_days).and_call_original
      Settings::UserExperience.set_feed_lookback_days(5, subforem_id: default_subforem.id)

      event_time = Time.current
      expect(described_class.article_freshness_multiplier(event_time - 5.days, event_time)).to eq(1.0)
    end

    it "returns 1.0 when published_at is nil" do
      expect(described_class.article_freshness_multiplier(nil, Time.current)).to eq(1.0)
    end
  end

  describe ".update_single_feed_config_counters" do
    let(:feed_config) { create(:feed_config, feed_success_score: 0.0, feed_impressions_count: 0) }
    let(:user1)       { create(:user) }
    let(:user2)       { create(:user) }
    let(:article)     { create(:article, user: user1) }

    before do
      allow(ThrottledCall).to receive(:perform).and_yield
      allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(10)
    end

    # Feed config scoring only reads each event's article published_at, so events share one fresh
    # article instead of letting the factory create (and author) a new article per event.
    def create_event(category, user)
      create(:feed_event, category: category, feed_config: feed_config, article: article, user: user,
                          article_position: 1)
    end

    it "prefers two returning members over one frequent visitor at equal engagement" do
      FeatureFlag.enable(:taper_feed_config_repeat_visits)
      concentrated = create(:feed_config)
      [feed_config, concentrated].each do |config|
        [user1, user2].each do |user|
          create(:feed_event, feed_config: config, article: article, user: user, category: :impression)
        end
        create(:feed_event, feed_config: config, article: article, user: user1, category: :click, article_position: 1)
      end

      [1, 2, 1, 2].each { |n| FeedConfig.record_repeat_visit(feed_config.id, repeat_number: n) }
      1.upto(5) { |n| FeedConfig.record_repeat_visit(concentrated.id, repeat_number: n) }
      described_class.bulk_update_counters_by_feed_config_id([feed_config.id, concentrated.id])

      expect(feed_config.reload.feed_success_score).to eq((1.5 + 4) / 2)
      expect(concentrated.reload.feed_repeat_visits_count).to eq(5)
      expect(concentrated.feed_success_score).to be < feed_config.feed_success_score
    end

    it "keeps past credit and the power-user multiplier when reconciling discounted returns" do
      FeatureFlag.enable(:taper_feed_config_repeat_visits)
      feed_config.update!(targeting_bucket: FeedConfig::BUCKET_FEED_POWER_USER, feed_repeat_visits_count: 2)
      FeedConfig.record_repeat_visit(feed_config.id, repeat_number: 3)
      expect(feed_config.reload.feed_success_score).to eq(0.0)

      create_event(:impression, user1)
      expect(feed_config.reload.feed_success_score).to be_within(0.000001).of(4.0)
      FeedConfig.record_repeat_visit(feed_config.id, repeat_number: 4)
      expect(feed_config.reload.feed_success_score).to be_within(0.000001).of(4.75)

      FeatureFlag.disable(:taper_feed_config_repeat_visits)
      create_event(:impression, user2)
      expect(feed_config.reload.feed_success_score).to be_within(0.000001).of(4.75 / 2)
      expect(feed_config.feed_repeat_visits_count).to eq(4)
    end

    it "adds return credit to engagement and reconciles the denominator as new viewers arrive" do
      create_event(:impression, user1)
      create_event(:click, user1)
      FeedConfig.record_repeat_visit(feed_config.id)
      FeedConfig.record_repeat_visit(feed_config.id)
      expect(feed_config.reload.feed_success_score).to eq(3.5)

      create_event(:impression, user2)
      expect(feed_config.reload.feed_impression_users_count).to eq(2)
      expect(feed_config.feed_success_score).to eq(1.75)
      described_class.update_single_feed_config_counters(feed_config.id)
      expect(feed_config.reload.feed_success_score).to eq(1.75)
      expect(feed_config.feed_repeat_visits_count).to eq(2)
    end

    it "uses a 1.5 repeat-visit multiplier for feed_power_user configs" do
      feed_config.update!(targeting_bucket: FeedConfig::BUCKET_FEED_POWER_USER)
      create_event(:impression, user1)
      create_event(:click, user1)
      FeedConfig.record_repeat_visit(feed_config.id)
      FeedConfig.record_repeat_visit(feed_config.id)
      expect(feed_config.reload.feed_success_score).to eq(4.5)

      create_event(:impression, user2)
      expect(feed_config.reload.feed_impression_users_count).to eq(2)
      expect(feed_config.feed_success_score).to eq(2.25)
      described_class.update_single_feed_config_counters(feed_config.id)
      expect(feed_config.reload.feed_success_score).to eq(2.25)
      expect(feed_config.feed_repeat_visits_count).to eq(2)
    end

    it "preserves a repeat visit arriving between aggregation and the score update" do
      create_event(:impression, user1)
      allow(described_class).to receive(:calculate_feed_config_counters).and_wrap_original do |method, *args|
        counters = method.call(*args)
        FeedConfig.record_repeat_visit(feed_config.id)
        counters
      end

      described_class.update_single_feed_config_counters(feed_config.id)
      expect(feed_config.reload.feed_success_score).to eq(1.0)
      expect(feed_config.feed_repeat_visits_count).to eq(1)
    end

    it "stores return credit before the first impression and includes it on the next feedback refresh" do
      FeedConfig.record_repeat_visit(feed_config.id)
      expect(feed_config.reload.feed_repeat_visits_count).to eq(1)
      expect(feed_config.feed_success_score).to eq(0.0)

      create_event(:impression, user1)
      expect(feed_config.reload.feed_success_score).to eq(1.0)
    end

    context "when impression events exist for the feed config on newly published articles" do
      before do
        # Two distinct impression events
        create_event("impression", user1)
        create_event("impression", user2)
        # One click event: POWER(2.0/3, article_position - 1) with article_position 1 gives 1 * 1.5 freshness.
        create_event("click", user1)
        # One reaction event from user1: multiplier = reaction_multiplier * 2 * 1.5 freshness.
        create_event("reaction", user1)
        # One comment event from user2: multiplier = comment_multiplier * 2 * 1.5 freshness.
        create_event("comment", user2)
        # One extended pageview event from user2: multiplier = 1 * 1.5 freshness.
        create_event("extended_pageview", user2)
      end

      it "calculates and updates the feed config counters with the 1.5x freshness boost",
         :aggregate_failures do
        # Distinct impression users: 2.
        # All articles were just published (< 12h old), so each receives 1.5x freshness multiplier.
        expected_score = ((1 + 1 + (reaction_multiplier * 2) + (comment_multiplier * 2)) * 1.5) / 2.0

        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.update_single_feed_config_counters(feed_config.id)
        end
        feed_config.reload

        # One aggregate over impressions, one row read of engagement events.
        expect(queries.grep(/FROM "feed_events"/).size).to eq(2)
        expect(feed_config.feed_success_score).to be_within(0.0001).of(expected_score)
        expect(feed_config.feed_impressions_count).to eq(2)
      end
    end

    context "when impressions far outnumber engagement" do
      it "never loads impression rows into Ruby", :aggregate_failures do
        create_event("impression", user1)
        create_event("impression", user1)
        create_event("impression", user2)
        create_event("click", user1)

        plucked = []
        allow(ForemNative).to receive(:aggregate_feed_config_counters).and_wrap_original do |method, rows, days|
          plucked.concat(rows)
          method.call(rows, days)
        end

        described_class.update_single_feed_config_counters(feed_config.id)
        feed_config.reload

        expect(plucked.count { |row| row.first == "impression" }).to eq(1)
        expect(feed_config.feed_impressions_count).to eq(3)
        expect(feed_config.feed_impression_users_count).to eq(2)
        expect(feed_config.feed_success_score).to be_within(0.0001).of(1.5 / 2.0)
      end
    end

    context "when some events have no user" do
      it "counts anonymous events as one distinct user" do
        2.times { create_event("impression", nil) }
        create_event("impression", user1)
        create_event("click", nil)

        described_class.update_single_feed_config_counters(feed_config.id)
        feed_config.reload

        expect(feed_config.feed_success_score).to be_within(0.0001).of(1.5 / 2.0)
        expect(feed_config.feed_impressions_count).to eq(3)
      end
    end

    context "when engagement events occur on articles of varying ages" do
      let(:old_article) { create(:article, :past, user: user1, past_published_at: 15.days.ago) }
      let(:mid_article) { create(:article, :past, user: user1, past_published_at: 2.days.ago) }
      let(:new_article) { create(:article, :past, user: user1, past_published_at: 2.hours.ago) }

      it "rewards newer articles up to 1.5x, decays older articles, and uses highest freshness per user",
         :aggregate_failures do
        create(:feed_event, category: "impression", feed_config: feed_config, article: old_article, user: user1,
                            article_position: 1)
        click_old = create(:feed_event, category: "click", feed_config: feed_config, article: old_article,
                                        user: user1, article_position: 1)
        reaction_mid = create(:feed_event, category: "reaction", feed_config: feed_config, article: mid_article,
                                           user: user1, article_position: 1)
        pageview_new = create(:feed_event, category: "extended_pageview", feed_config: feed_config,
                                           article: new_article, user: user1, article_position: 1)

        described_class.update_single_feed_config_counters(feed_config.id)
        feed_config.reload

        old_mult = described_class.article_freshness_multiplier(old_article.published_at, click_old.created_at)
        mid_mult = described_class.article_freshness_multiplier(mid_article.published_at, reaction_mid.created_at)
        new_mult = described_class.article_freshness_multiplier(new_article.published_at, pageview_new.created_at)

        expect(old_mult).to eq(1.0)
        expect(mid_mult).to be_between(1.0, 1.5).exclusive
        expect(new_mult).to eq(1.5)

        expected_score = (1.0 * old_mult) + (reaction_multiplier * 2 * mid_mult) + (1.0 * new_mult)
        expect(feed_config.feed_success_score).to be_within(0.0001).of(expected_score)

        described_class.where(feed_config_id: feed_config.id).where.not(category: :impression).delete_all
        create(:feed_event, category: "reaction", feed_config: feed_config, article: old_article, user: user1,
                            article_position: 1)
        create(:feed_event, category: "reaction", feed_config: feed_config, article: new_article, user: user1,
                            article_position: 1)

        described_class.update_single_feed_config_counters(feed_config.id)
        feed_config.reload

        expect(feed_config.feed_success_score).to be_within(0.0001).of(reaction_multiplier * 2 * 1.5)
      end
    end

    context "when no impression events exist for the feed config" do
      before do
        create_event("click", user1)
        create_event("reaction", user1)
      end

      it "does not update feed config counters" do
        original_score       = feed_config.feed_success_score
        original_impressions = feed_config.feed_impressions_count

        described_class.update_single_feed_config_counters(feed_config.id)
        feed_config.reload

        expect(feed_config.feed_success_score).to eq(original_score)
        expect(feed_config.feed_impressions_count).to eq(original_impressions)
      end
    end

    context "when an engagement event follows an impression within the throttle window", :throttled_call do
      it "updates the feed config score without being blocked by the impression throttle key" do
        create(
          :feed_event,
          category: "impression",
          article: article,
          feed_config: feed_config,
          user: user1,
          article_position: 1,
        )
        expect(feed_config.reload.feed_impressions_count).to eq(1)
        expect(feed_config.feed_success_score).to eq(0.0)

        create(
          :feed_event,
          category: "click",
          article: article,
          feed_config: feed_config,
          user: user1,
          article_position: 1,
        )
        expect(feed_config.reload.feed_success_score).to eq(1.5)
      end

      it "continues updating impression counters on every batch until reaching LOW_IMPRESSION_COUNT, then throttles" do
        create(
          :feed_event,
          category: "impression",
          article: article,
          feed_config: feed_config,
          user: user1,
          article_position: 1,
        )
        expect(feed_config.reload.feed_impressions_count).to eq(1)

        create(
          :feed_event,
          category: "impression",
          article: article,
          feed_config: feed_config,
          user: user2,
          article_position: 2,
        )
        expect(feed_config.reload.feed_impressions_count).to eq(2)

        described_class.insert_all(
          Array.new(FeedConfig::LOW_IMPRESSION_COUNT - 2) do |i|
            {
              article_id: article.id,
              user_id: user1.id,
              feed_config_id: feed_config.id,
              category: :impression,
              article_position: i + 3,
              context_type: "home"
            }
          end,
        )
        described_class.update_single_feed_config_counters(feed_config.id)
        expect(feed_config.reload.feed_impressions_count).to eq(FeedConfig::LOW_IMPRESSION_COUNT)

        # Once at or above LOW_IMPRESSION_COUNT, subsequent impression updates within 5 minutes are throttled
        described_class.insert_all(
          [
            {
              article_id: article.id,
              user_id: user2.id,
              feed_config_id: feed_config.id,
              category: :impression,
              article_position: 1,
              context_type: "home"
            },
          ],
        )
        described_class.update_single_feed_config_counters(feed_config.id)
        expect(feed_config.reload.feed_impressions_count).to eq(FeedConfig::LOW_IMPRESSION_COUNT)
      end
    end
  end

  describe ".bulk_update_counters_by_feed_config_id" do
    let(:feed_config) { create(:feed_config, feed_success_score: 0.0, feed_impressions_count: 0) }
    let(:user1)       { create(:user) }

    before do
      allow(ThrottledCall).to receive(:perform).and_yield
    end

    it "updates counters for unique feed_config_ids" do
      article = create(:article, user: user1)
      described_class.insert_all(
        [
          {
            article_id: article.id,
            user_id: user1.id,
            feed_config_id: feed_config.id,
            category: :impression,
            article_position: 1,
            context_type: "home"
          },
          {
            article_id: article.id,
            user_id: user1.id,
            feed_config_id: feed_config.id,
            category: :click,
            article_position: 1,
            context_type: "home"
          },
        ],
      )

      described_class.bulk_update_counters_by_feed_config_id([feed_config.id, feed_config.id, nil])
      feed_config.reload

      expect(feed_config.feed_impressions_count).to eq(1)
      expect(feed_config.feed_success_score).to eq(1.5)
    end
  end

  describe "after_save .create_feed_config_offshoot" do
    let(:article)     { create(:article, user: user) }
    let(:user)        { create(:user) }
    let(:feed_config) { create(:feed_config, feed_impressions_count: FeedConfig::LOW_IMPRESSION_COUNT) }

    before do
      allow(ThrottledCall).to receive(:perform).and_yield
    end

    context "when feed_config is proven and category is reaction or comment" do
      it "starts an offshoot without the parent's return counts or discount" do
        feed_config.update!(feed_repeat_visits_count: 4, feed_repeat_visit_discount: 0.5)
        expect do
          create(:feed_event, feed_config: feed_config, article: article, user: user, category: "reaction")
        end.to change(FeedConfig, :count).by(1)

        expect(FeedConfig.last).to have_attributes(feed_repeat_visits_count: 0, feed_repeat_visit_discount: 0.0)
      end

      it "calls create_slightly_modified_clone! on the feed_config", :aggregate_failures do
        allow(feed_config).to receive(:create_slightly_modified_clone!)
        create(:feed_event, feed_config: feed_config, article: article, user: user, category: "reaction")
        create(:feed_event, feed_config: feed_config, article: article, user: user, category: "comment")
        expect(feed_config).to have_received(:create_slightly_modified_clone!).twice
      end
    end

    context "when cloning into specific targeting buckets" do
      before { feed_config }

      it "clones into feed_new_user for a recently registered user on reaction, comment, or extended_pageview" do
        new_user = create(:user, registered_at: 2.days.ago)
        expect do
          create(:feed_event, feed_config: feed_config, article: article, user: new_user,
                              category: "extended_pageview", context_type: "home")
        end.to change(FeedConfig, :count).by(1)

        expect(FeedConfig.last.targeting_bucket).to eq(FeedConfig::BUCKET_FEED_NEW_USER)
      end

      it "clones into digest for email context on click or extended_pageview" do
        expect do
          create(:feed_event, feed_config: feed_config, article: article, user: user,
                              category: "click", context_type: "email")
        end.to change(FeedConfig, :count).by(1)

        expect(FeedConfig.last.targeting_bucket).to eq(FeedConfig::BUCKET_DIGEST)
      end

      it "clones into feed_active_user when an active user reacts or comments, but not on click" do
        active_user = create(:user, registered_at: 30.days.ago)
        views = [1.day.ago, 2.days.ago, 3.days.ago].map { |ts| [article.id, ts, 30] }
        create(:user_activity, user: active_user, recently_viewed_articles: views)

        allow(FeedConfig).to receive(:targeting_bucket_for).and_call_original
        expect do
          create(:feed_event, feed_config: feed_config, article: article, user: active_user,
                              category: "click", context_type: "home")
        end.not_to change(FeedConfig, :count)
        expect(FeedConfig).not_to have_received(:targeting_bucket_for)

        expect do
          create(:feed_event, feed_config: feed_config, article: article, user: active_user,
                              category: "reaction", context_type: "home")
        end.to change(FeedConfig, :count).by(1)

        expect(FeedConfig.last.targeting_bucket).to eq(FeedConfig::BUCKET_FEED_ACTIVE_USER)
      end

      it "throttles independently per targeting bucket", :throttled_call do
        feed_config
        new_user = create(:user, registered_at: 1.day.ago)
        casual_user = create(:user, registered_at: 30.days.ago)

        expect do
          create(:feed_event, feed_config: feed_config, article: article, user: new_user,
                              category: "reaction", context_type: "home")
          create(:feed_event, feed_config: feed_config, article: article, user: casual_user,
                              category: "reaction", context_type: "home")
          create(:feed_event, feed_config: feed_config, article: article, user: new_user,
                              category: "click", context_type: "email")
        end.to change(FeedConfig, :count).by(3)

        buckets = FeedConfig.order(:id).last(3).map(&:targeting_bucket)
        expect(buckets).to contain_exactly(
          FeedConfig::BUCKET_FEED_NEW_USER,
          FeedConfig::BUCKET_FEED_CASUAL_USER,
          FeedConfig::BUCKET_DIGEST,
        )
      end
    end

    context "when multiple reactions occur within the throttle window", :throttled_call do
      it "throttles offshoot creation to at most one clone per window" do
        feed_config

        expect do
          create(:feed_event, feed_config: feed_config, article: article, user: user, category: "reaction")
          create(:feed_event, feed_config: feed_config, article: article, user: create(:user), category: "comment")
        end.to change(FeedConfig, :count).by(1)
      end
    end

    context "when offshoot conditions are not met" do
      it "does not clone when impressions are below threshold, category is click, feed_config is nil, or archived",
         :aggregate_failures do
        low_config = create(:feed_config, feed_impressions_count: FeedConfig::LOW_IMPRESSION_COUNT - 1)
        archived_config = create(:feed_config, feed_impressions_count: FeedConfig::LOW_IMPRESSION_COUNT, archived: true)
        allow(low_config).to receive(:create_slightly_modified_clone!)
        allow(feed_config).to receive(:create_slightly_modified_clone!)
        allow(archived_config).to receive(:create_slightly_modified_clone!)

        expect do
          create(:feed_event, feed_config: low_config, article: article, user: user, category: "reaction")
          create(:feed_event, feed_config: feed_config, article: article, user: user, category: "click")
          create(:feed_event, feed_config: nil, article: article, user: user, category: "reaction")
          create(:feed_event, feed_config: archived_config, article: article, user: user, category: "reaction")
        end.not_to change(FeedConfig, :count)

        expect(low_config).not_to have_received(:create_slightly_modified_clone!)
        expect(feed_config).not_to have_received(:create_slightly_modified_clone!)
        expect(archived_config).not_to have_received(:create_slightly_modified_clone!)
      end
    end
  end
end
