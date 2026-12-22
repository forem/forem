require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable Layout/TrailingWhitespace, Style/Send, Style/TrailingCommaInArguments, RSpec/NestedGroups, Rails/DurationArithmetic, RSpec/LeadingSubject, RSpec/MessageSpies, RSpec/SubjectStub, Layout/ArgumentAlignment, RSpec/AnyInstance, Style/CollectionMethods, Style/SlicingWithRange, Style/TrailingCommaInArrayLiteral
RSpec.describe Articles::Feeds::Custom, type: :service do
  before_all { RequestStore.clear! }

  # In test environment, TIME_AGO_MAX is 90.days.ago.
  let_it_be(:shared_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:user) { shared_user }
  # Stub feed_config to return a string rather than a Proc.
  let(:feed_config) { build(:feed_config) }
  # Create articles that are published within the allowed time window.
  let(:high_score_article) { create_feed_article(score: 100, days_ago: 1) }
  let(:medium_score_article) { create_feed_article(score: 50, days_ago: 2) }
  let(:low_score_article) { create_feed_article(score: 10, days_ago: 5) }
  # Create an article published outside of the allowed window.
  let(:old_article) { create_feed_article(score: 80, days_ago: 100) }

  before do
    allow(feed_config).to receive(:score_sql).with(user).and_return("articles.score")
  end

  def create_feed_article(score:, days_ago: 1, **attrs)
    create(:article, :past, user: author, with_tags: false, with_main_image: false,
                            published: true, score: score, past_published_at: days_ago.days.ago, **attrs)
  end

  subject(:feed) do
    described_class.new(
      user: user,
      number_of_articles: 100,
      page: 1,
      feed_config: feed_config
    )
  end

  describe "#default_home_feed" do
    context "when feed_config or user is nil" do
      let(:user) { build_stubbed(:user) }

      it "returns an empty array if feed_config or user is nil", :aggregate_failures do
        feed_with_nil_config = described_class.new(user: user, feed_config: nil)
        expect(feed_with_nil_config.default_home_feed).to eq([])

        feed_with_nil_user = described_class.new(user: nil, feed_config: feed_config)
        expect(feed_with_nil_user.default_home_feed).to eq([])
      end
    end

    context "when valid feed_config and user are provided" do
      let_it_be(:high_score_article, refind: true) { create_feed_article(score: 100, days_ago: 1) }
      let_it_be(:medium_score_article, refind: true) { create_feed_article(score: 50, days_ago: 2) }
      let_it_be(:low_score_article, refind: true) { create_feed_article(score: 10, days_ago: 5) }
      let_it_be(:old_article, refind: true) { create_feed_article(score: 80, days_ago: 100) }

      it "filters by lookback windows and applies pagination", :aggregate_failures do
        result = feed.default_home_feed.to_a

        # Articles older than TIME_AGO_MAX (90 days) should be excluded.
        expect(result).to include(high_score_article, medium_score_article, low_score_article)
        expect(result).not_to include(old_article)

        # Since all articles are recent (within a week), they will be shuffled
        # So we check that all expected articles are present but order may vary
        expect(result).to contain_exactly(high_score_article, medium_score_article, low_score_article)

        # Set a long lookback period.
        allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(200)
        
        result = feed.default_home_feed.to_a

        # Articles older than TIME_AGO_MAX (90 days) should be included.
        expect(result).to include(high_score_article, medium_score_article, low_score_article, old_article)
        expect(result).to include(old_article) # Also included due to window

        # Since computed_score equals articles.score, the feed should be ordered by score descending.
        expect(result).to eq([high_score_article, old_article, medium_score_article, low_score_article])

        # Set a short lookback period.
        allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(3)

        result = feed.default_home_feed.to_a

        # Articles older than 3 days should be excluded.
        expect(result).to include(high_score_article, medium_score_article)
        expect(result).not_to include(low_score_article, old_article)

        # Since all articles are recent (within a week), they will be shuffled
        expect(result).to contain_exactly(high_score_article, medium_score_article)

        allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(10)
        # 72 hours (3 days) should include 1-day and 2-day articles, but exclude 5-day low_score_article
        feed_config.feed_lookback_hours = 72

        result = feed.default_home_feed.to_a
        expect(result).to contain_exactly(high_score_article, medium_score_article)

        # Hard setting is 3 days (72 hours); config tries to look back 240 hours (10 days)
        allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(3)
        feed_config.feed_lookback_hours = 240

        result = feed.default_home_feed.to_a
        # 5-day-old low_score_article must still be excluded by the 3-day hard cap
        expect(result).to contain_exactly(high_score_article, medium_score_article)

        allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(90)
        feed_config.feed_lookback_hours = nil
        # Create an extra 30-day-old article so page 2 verifies both pagination and the 90-day nil-hours lookback.
        extra_article = create_feed_article(score: 20, days_ago: 30)

        paged_feed = described_class.new(
          user: user,
          number_of_articles: 2,
          page: 2,
          feed_config: feed_config
        )
        result = paged_feed.default_home_feed.to_a
        expect(result.size).to eq(2)
        expect(result).to eq([extra_article, low_score_article])
      end

      it "filters out blocked articles" do
        blocked_user = create(:user, :without_profile, profile_image: nil)
        a = create_feed_article(score: 90, user: blocked_user, past_published_at: Time.current - 1.day)
        create(:user_block, blocker: user, blocked: blocked_user, config: "default")
        result = feed.default_home_feed.to_a
        expect(result).not_to include(a)
      end

      context "when articles belong to the current subforem" do
        let(:subforem) { create(:subforem) }

        before do
          Article.where(id: [high_score_article.id, medium_score_article.id, low_score_article.id])
            .update_all(subforem_id: subforem.id)
          RequestStore.store[:subforem_id] = subforem.id
        end

        after { RequestStore.store.delete(:subforem_id) }

        it "loads the feed without querying subforems" do
          subforem_queries = []
          callback = lambda do |_name, _start, _finish, _id, payload|
            subforem_queries << payload[:sql] if payload[:sql].include?('"subforems"')
          end

          result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            feed.default_home_feed.to_a
          end

          expect(result).to contain_exactly(high_score_article, medium_score_article, low_score_article)
          expect(subforem_queries).to be_empty
        end
      end

      context "when user has antifollowed tags" do
        let!(:hidden_article) { create_feed_article(score: 70, with_tags: true, tags: "hidden") }
        let!(:visible_article) { create_feed_article(score: 60, with_tags: true, tags: "visible") }

        before do
          # Stub the user's antifollowed tags.
          allow(user).to receive(:cached_antifollowed_tag_names).and_return(["hidden"])
        end

        it "excludes articles tagged with antifollowed tags across both query modes", :aggregate_failures do
          result = feed.default_home_feed.to_a
          expect(result).not_to include(hidden_article)
          expect(result).to include(visible_article)

          allow(ENV).to receive(:[]).and_call_original
          allow(ENV).to receive(:[]).with("OPTIMIZED_FEED_TAGS_QUERY").and_return("true")

          result = feed.default_home_feed.to_a
          expect(result).not_to include(hidden_article)
          expect(result).to include(visible_article)
        end
      end

      context "when all articles are recent (within a week)" do
        it "randomly shuffles top 5 recent articles and skips shuffle when older exist", :aggregate_failures do
          [90, 80, 70, 60].each_with_index do |score, idx|
            create_feed_article(score: score, days_ago: idx + 1)
          end

          # Create a feed with only recent articles to ensure shuffling is triggered
          recent_feed = described_class.new(
            user: user,
            number_of_articles: 10,
            page: 1,
            feed_config: feed_config
          )
          
          result = recent_feed.default_home_feed.to_a
          
          # Filter to only recent articles for this test
          recent_articles = result.select { |article| article.published_at > 1.week.ago }
          
          # Should have some recent articles
          expect(recent_articles.size).to be >= 5
          
          # The top 5 articles should be shuffled (order may vary)
          top_five = recent_articles.first(5)
          expect(top_five.size).to eq(5)
          
          # Articles after position 5 should remain in their original order (by score)
          rest = recent_articles[5..-1]
          if rest.size >= 2
            # Verify that the rest are in score order (no shuffling)
            expect(rest.first.score).to be >= rest.last.score
          end

          # Create one old article to make the feed not entirely recent
          # Give it a high score so it appears in the feed (8 days: older than a week, inside the 10-day lookback)
          create_feed_article(score: 200, days_ago: 8)
          
          # Use a larger feed to ensure the old article is included
          large_feed = described_class.new(
            user: user,
            number_of_articles: 20,
            page: 1,
            feed_config: feed_config
          )
          
          result = large_feed.default_home_feed.to_a
          
          # Verify that not all articles are recent (which would trigger shuffling)
          expect(result.all? { |article| article.published_at > 1.week.ago }).to be false
          
          # Check that articles are in score order (no shuffling occurred)
          # Since we added an old article, the feed should be in score order
          if result.size >= 2
            expect(result.first.score).to be >= result[1].score
          end
          
          # Verify that we have some old articles in the result
          old_articles = result.select { |article| article.published_at <= 1.week.ago }
          expect(old_articles).not_to be_empty
        end

        it "handles feeds with fewer than 5 articles correctly" do
          # Uses the 3 base recent articles (< 5)
          small_feed = described_class.new(
            user: user,
            number_of_articles: 10,
            page: 1,
            feed_config: feed_config
          )
          
          result = small_feed.default_home_feed.to_a
          
          # Should contain at least 3 articles (may be more due to other test data)
          expect(result.size).to be >= 3
          
          # All articles should be recent (within a week)
          expect(result.all? { |article| article.published_at > 1.week.ago }).to be true
          
          # All articles should be shuffled (since they're all in the "top 5")
          # We can't easily test the shuffling since it's random, but we can verify
          # that all articles are present and recent
        end

        it "materializes the feed in one articles query without an empty? existence check when shuffle_weight is 0",
           :aggregate_failures do
          feed_config.shuffle_weight = 0.0
          zero_shuffle_feed = described_class.new(
            user: user,
            number_of_articles: 10,
            page: 1,
            feed_config: feed_config,
          )

          queries = []
          callback = lambda do |_name, _start, _finish, _id, payload|
            next if payload[:name] == "SCHEMA"

            queries << payload[:sql]
          end

          result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            zero_shuffle_feed.default_home_feed.to_a
          end

          article_queries = queries.grep(/FROM "articles"/)
          expect(result).to include(high_score_article, medium_score_article, low_score_article)
          expect(article_queries.size).to eq(1)
          expect(queries.grep(/SELECT 1 AS one FROM "articles"/)).to be_empty
          expect(queries.grep(/FROM "context_notes"/)).to be_empty
        end
      end
    end
  end

  describe "dynamic shuffle count based on recent page views" do
    let(:user_activity) { build_stubbed(:user_activity) }
    let(:user) { build_stubbed(:user, user_activity: user_activity) }

    context "when recent_page_views_shuffle_weight is 0" do
      before do
        feed_config.recent_page_views_shuffle_weight = 0.0
      end

      it "uses default shuffle behavior (top 5) regardless of page view recency" do
        articles = Array.new(5) { build_stubbed(:article, published_at: 1.hour.ago) }

        # Set recent page view that would normally trigger larger shuffle
        user_activity.recently_viewed_articles = [[123, 30.minutes.ago]]

        custom_feed = described_class.new(
          user: user,
          number_of_articles: 15,
          page: 1,
          feed_config: feed_config
        )

        # Should use default behavior and not call calculate_dynamic_shuffle_count
        expect(custom_feed).not_to receive(:calculate_dynamic_shuffle_count)
        
        result = custom_feed.send(:shuffle_top_five_if_recent, articles)
        expect(result.size).to be >= 5
      end
    end

    context "when user has no recent page views" do
      before do
        feed_config.recent_page_views_shuffle_weight = 1.0
        user_activity.recently_viewed_articles = []
      end

      it "shuffles only top 5 articles (default behavior)" do
        articles = Array.new(5) { build_stubbed(:article, published_at: 1.hour.ago) }

        result = feed.send(:shuffle_top_five_if_recent, articles)
        expect(result.size).to be >= 5
      end
    end

    context "when user has recent page views and weight > 0" do
      before do
        feed_config.recent_page_views_shuffle_weight = 1.0
      end

      context "with page view within 1 hour" do
        let(:user) { shared_user }

        before do
          allow(user).to receive(:user_activity).and_return(user_activity)
          user_activity.recently_viewed_articles = [[123, 30.minutes.ago]]
        end

        it "shuffles top 20 articles", :aggregate_failures do
          high_score_article
          allow(feed).to receive(:calculate_dynamic_shuffle_count).and_call_original
          expect(feed.default_home_feed.to_a).to eq([high_score_article])
          expect(feed).to have_received(:calculate_dynamic_shuffle_count)

          articles = Array.new(25) { build_stubbed(:article, published_at: 1.hour.ago) }
          allow(feed).to receive(:apply_subforem_filters).and_return(articles)
          allow_any_instance_of(Array).to receive(:shuffle, &:reverse)
          expect(feed.default_home_feed).to eq(articles.first(20).reverse + articles.drop(20))
        end
      end

      context "with page view 2 hours ago" do
        before do
          user_activity.recently_viewed_articles = [[123, 2.hours.ago]]
        end

        it "shuffles top 18 articles" do
          # Test that the logic calculates 18 for 2 hours ago
          custom_feed = described_class.new(
            user: user,
            number_of_articles: 30,
            page: 1,
            feed_config: feed_config
          )
          
          shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
          expect(shuffle_count).to eq(18)
        end
      end

      context "with page view 15 hours ago" do
        before do
          user_activity.recently_viewed_articles = [[123, 15.hours.ago]]
        end

        it "shuffles minimum 5 articles" do
          custom_feed = described_class.new(
            user: user,
            number_of_articles: 15,
            page: 1,
            feed_config: feed_config
          )
          
          shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
          expect(shuffle_count).to eq(5) # Minimum
        end
      end

      context "with weight multiplier of 0.5" do
        before do
          feed_config.recent_page_views_shuffle_weight = 0.5
          user_activity.recently_viewed_articles = [[123, 1.hour.ago]]
        end

        it "applies weight multiplier correctly" do
          custom_feed = described_class.new(
            user: user,
            number_of_articles: 30,
            page: 1,
            feed_config: feed_config
          )
          
          shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
          # 1 hour ago = base 19, * 0.5 = 9.5, rounded = 10
          expect(shuffle_count).to eq(10)
        end
      end

      context "with weight multiplier of 2.0" do
        before do
          feed_config.recent_page_views_shuffle_weight = 2.0
          user_activity.recently_viewed_articles = [[123, 1.hour.ago]]
        end

        it "caps at maximum 20 articles" do
          custom_feed = described_class.new(
            user: user,
            number_of_articles: 30,
            page: 1,
            feed_config: feed_config
          )
          
          shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
          # 1 hour ago = base 19, * 2.0 = 38, capped at 20
          expect(shuffle_count).to eq(20)
        end
      end

      context "with very low weight resulting in less than 5" do
        before do
          feed_config.recent_page_views_shuffle_weight = 0.1
          user_activity.recently_viewed_articles = [[123, 10.hours.ago]]
        end

        it "ensures minimum of 5 articles" do
          custom_feed = described_class.new(
            user: user,
            number_of_articles: 30,
            page: 1,
            feed_config: feed_config
          )
          
          shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
          # 10 hours ago = base 11, * 0.1 = 1.1, rounded = 1, but minimum is 5
          expect(shuffle_count).to eq(5)
        end
      end
    end

    context "when user has no user_activity" do
      let(:user_activity) { nil }

      before do
        feed_config.recent_page_views_shuffle_weight = 1.0
      end

      it "falls back to default shuffle count of 5" do
        custom_feed = described_class.new(
          user: user,
          number_of_articles: 30,
          page: 1,
          feed_config: feed_config
        )
        
        shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
        expect(shuffle_count).to eq(5)
      end
    end
  end

  describe "#calculate_dynamic_shuffle_count" do
    let(:user_activity) { build_stubbed(:user_activity) }
    let(:user) { build_stubbed(:user, user_activity: user_activity) }
    
    before do
      feed_config.recent_page_views_shuffle_weight = 1.0
    end

    subject(:custom_feed) do
      described_class.new(
        user: user,
        number_of_articles: 30,
        page: 1,
        feed_config: feed_config
      )
    end

    it "calculates correct shuffle count for various time intervals" do
      test_cases = [
        { hours_ago: 0.5, expected: 20 },
        { hours_ago: 1, expected: 19 },
        { hours_ago: 2, expected: 18 },
        { hours_ago: 5, expected: 15 },
        { hours_ago: 15, expected: 5 },
        { hours_ago: 25, expected: 5 }
      ]

      test_cases.each do |test_case|
        user_activity.recently_viewed_articles = [[123, test_case[:hours_ago].hours.ago]]
        
        shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
        expect(shuffle_count).to eq(test_case[:expected]), 
          "Expected #{test_case[:expected]} for #{test_case[:hours_ago]} hours ago, got #{shuffle_count}"
      end
    end

    it "handles edge cases correctly" do
      # No recent page views
      user_activity.recently_viewed_articles = []
      expect(custom_feed.send(:calculate_dynamic_shuffle_count)).to eq(5)

      # Nil recently_viewed_articles
      user_activity.recently_viewed_articles = nil
      expect(custom_feed.send(:calculate_dynamic_shuffle_count)).to eq(5)

      # Empty page view entry
      user_activity.recently_viewed_articles = [[]]
      expect(custom_feed.send(:calculate_dynamic_shuffle_count)).to eq(5)

      # Invalid timestamp format
      user_activity.recently_viewed_articles = [[123, "invalid"]]
      expect { custom_feed.send(:calculate_dynamic_shuffle_count) }.not_to raise_error
      expect(custom_feed.send(:calculate_dynamic_shuffle_count)).to eq(5)

      # Very old page view (should default to minimum)
      user_activity.recently_viewed_articles = [[123, 100.hours.ago]]
      expect(custom_feed.send(:calculate_dynamic_shuffle_count)).to eq(5)
    end

    it "handles fractional weights correctly" do
      feed_config.recent_page_views_shuffle_weight = 0.33
      user_activity.recently_viewed_articles = [[123, 1.hour.ago]]
      
      shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
      # 1 hour ago = base 19, * 0.33 = 6.27, rounded = 6
      expect(shuffle_count).to eq(6)
    end

    it "handles negative weights by using default behavior" do
      feed_config.recent_page_views_shuffle_weight = -1.0
      user_activity.recently_viewed_articles = [[123, 1.hour.ago]]

      # Should not use dynamic shuffle when weight is negative
      expect(custom_feed).not_to receive(:calculate_dynamic_shuffle_count)

      articles = Array.new(5) { build_stubbed(:article, published_at: 1.hour.ago) }
      result = custom_feed.send(:shuffle_top_five_if_recent, articles)
      expect(result.size).to eq(5)
    end

    it "handles extremely large weights" do
      feed_config.recent_page_views_shuffle_weight = 1000.0
      user_activity.recently_viewed_articles = [[123, 1.hour.ago]]
      
      shuffle_count = custom_feed.send(:calculate_dynamic_shuffle_count)
      # Should be capped at 20 regardless of large weight
      expect(shuffle_count).to eq(20)
    end
  end

  describe "public interface aliases" do
    let(:user) { build_stubbed(:user) }

    it "aliases feed and more_comments_minimal_weight_randomized to default_home_feed", :aggregate_failures do
      expect(feed.method(:feed)).to eq(feed.method(:default_home_feed))
      expect(feed.method(:more_comments_minimal_weight_randomized))
        .to eq(feed.method(:default_home_feed))
    end
  end

  describe "AI disclosure preferences" do
    let!(:no_ai_article) { create_feed_article(score: 90, ai_disclosure_level: :no_ai) }
    let!(:some_ai_article) { create_feed_article(score: 85, ai_disclosure_level: :some_ai) }
    let!(:autonomous_article) { create_feed_article(score: 80, ai_disclosure_level: :fully_autonomous) }

    it "filters out fully autonomous articles or includes all based on preference", :aggregate_failures do
      user.setting.update(feed_ai_preference: :hide_fully_autonomous)
      result = feed.default_home_feed.to_a
      expect(result).to include(no_ai_article, some_ai_article)
      expect(result).not_to include(autonomous_article)

      user.setting.update(feed_ai_preference: :show_all)
      result = feed.default_home_feed.to_a
      expect(result).to include(no_ai_article, some_ai_article, autonomous_article)
    end
  end

  describe "performance optimizations" do
    let_it_be(:high_score_article, refind: true) { create_feed_article(score: 100, days_ago: 1) }
    let_it_be(:medium_score_article, refind: true) { create_feed_article(score: 50, days_ago: 2) }
    let_it_be(:low_score_article, refind: true) { create_feed_article(score: 10, days_ago: 5) }
    let_it_be(:old_article, refind: true) { create_feed_article(score: 80, days_ago: 100) }

    it "defers comments, limits columns, avoids reaction N+1s, and weighted-shuffles", :aggregate_failures do
      comment_queries = []
      callback = ->(*, payload) { comment_queries << payload[:sql] if payload[:sql].include?('FROM "comments"') }
      result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        feed.default_home_feed(comments_variant: "more_inclusive_recent_good_comments").to_a
      end
      first_article = result.first
      expect(first_article.association(:more_inclusive_recent_good_comments)).not_to be_loaded
      expect(comment_queries).to be_empty
      expect(first_article.has_attribute?(:title)).to be true
      expect(first_article.has_attribute?(:body_markdown)).to be false
      expect(first_article.has_attribute?(:semantic_embedding)).to be false

      create(:reaction, reactable: high_score_article, category: "like")
      reaction_queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        reaction_queries << payload[:sql] if payload[:sql].include?('"reactions"')
      end

      stories = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { feed.default_home_feed.to_a }

      expect(reaction_queries).to be_empty
      story = stories.find { |article| article.id == high_score_article.id }
      expect(story.public_reaction_categories.map(&:slug)).to eq([:like])

      candidates = [high_score_article, medium_score_article, low_score_article]
      shuffled = feed.__send__(:weighted_shuffle, candidates, 1.5)
      expect(shuffled).to match_array(candidates)

      allow(ForemNative).to receive(:weighted_shuffle).and_return(nil)
      fallback_shuffled = feed.__send__(:weighted_shuffle, candidates, 1.5)
      expect(fallback_shuffled).to match_array(candidates)
    end

    context "when semantic_similarity_weight is active for a user with an interest_embedding" do
      let_it_be(:user_activity, refind: true) { create(:user_activity, user: shared_user) }

      let(:interest_embedding) { [1.0, 0.0, 0.0] + Array.new(765, 0.0) }
      let(:aligned_embedding) { [1.0, 0.0, 0.0] + Array.new(765, 0.0) }
      let(:orthogonal_embedding) { [0.0, 1.0, 0.0] + Array.new(765, 0.0) }

      before do
        allow(feed_config).to receive(:score_sql).and_call_original
        user_activity.update_column(:interest_embedding, interest_embedding)
        high_score_article.update_column(:semantic_embedding, orthogonal_embedding)
        medium_score_article.update_column(:semantic_embedding, aligned_embedding)
        low_score_article.update_column(:semantic_embedding, orthogonal_embedding)
        FeedConfig.new.attributes.each_key do |attr|
          feed_config[attr] = 0.0 if attr.ends_with?("_weight") || attr.ends_with?("_rate")
        end
        feed_config.score_weight = 1.0
        feed_config.semantic_similarity_weight = 100.0
      end

      it "uses two-stage candidate pre-filtering and respects semantic_candidate_limit", :aggregate_failures do
        allow(feed).to receive(:shuffle_top_five_if_recent) { |articles| articles }

        executed_sql = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          executed_sql << payload[:sql] if payload[:sql].include?("computed_score")
        end

        result = nil
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          result = feed.default_home_feed.to_a
        end

        expect(executed_sql.size).to eq(1)
        query_sql = executed_sql.first
        expect(query_sql).to include('AND "articles"."id" IN (SELECT "articles"."id" FROM "articles"')
        expect(query_sql).to include("articles.semantic_embedding <=>")
        # medium_score_article (50 + 100 = 150) outranks high_score_article (100 + 0 = 100)
        expect(result.first).to eq(medium_score_article)

        custom_page_feed = described_class.new(
          user: user,
          number_of_articles: 18,
          page: 1,
          feed_config: feed_config,
        )

        feed_config.semantic_candidate_limit = 120
        expect(custom_page_feed.__send__(:semantic_candidate_limit)).to eq(120)

        feed_config.semantic_candidate_limit = 550
        expect(custom_page_feed.__send__(:semantic_candidate_limit)).to eq(550)

        feed_config.semantic_candidate_limit = 50
        expect(custom_page_feed.__send__(:semantic_candidate_limit)).to eq(FeedConfig::MIN_SEMANTIC_CANDIDATE_LIMIT)

        feed_config.semantic_candidate_limit = 2000
        expect(custom_page_feed.__send__(:semantic_candidate_limit)).to eq(FeedConfig::MAX_SEMANTIC_CANDIDATE_LIMIT)

        page_two_large_feed = described_class.new(
          user: user,
          number_of_articles: 100,
          page: 2,
          feed_config: feed_config,
        )
        feed_config.semantic_candidate_limit = 100
        expect(page_two_large_feed.__send__(:semantic_candidate_limit)).to eq(100)
      end

      it "keeps candidate windows disjoint across pages so no candidate is skipped or duplicated" do
        # Create 3 additional articles so we have 6 eligible articles total:
        # base scores: [100, 50, 40, 30, 20, 10]
        article_40 = create_feed_article(score: 40)
        article_40.update_column(:semantic_embedding, orthogonal_embedding)

        article_30 = create_feed_article(score: 30)
        # Give the 4th base-score article (in window 2 when window_size=3) a huge semantic boost
        # so its computed_score (30 + 100 = 130) exceeds window-1 articles (100, 40)
        article_30.update_column(:semantic_embedding, aligned_embedding)

        article_20 = create_feed_article(score: 20)
        article_20.update_column(:semantic_embedding, orthogonal_embedding)

        allow(feed_config).to receive(:effective_semantic_candidate_limit).and_return(3)

        # 1) Page size == window size (3): page 1 covers window 0, page 2 covers window 1
        page1_feed = described_class.new(user: user, number_of_articles: 3, page: 1, feed_config: feed_config)
        page2_feed = described_class.new(user: user, number_of_articles: 3, page: 2, feed_config: feed_config)
        allow(page1_feed).to receive(:shuffle_top_five_if_recent) { |articles| articles }
        allow(page2_feed).to receive(:shuffle_top_five_if_recent) { |articles| articles }

        page1_ids = page1_feed.default_home_feed.map(&:id)
        page2_ids = page2_feed.default_home_feed.map(&:id)

        # Window 0 ([100, 50, 40]) ranked by computed_score -> [50 (+100=150), 100 (+0=100), 40 (+0=40)]
        expect(page1_ids).to eq([medium_score_article.id, high_score_article.id, article_40.id])
        # Window 1 ([30, 20, 10]) ranked by computed_score -> [30 (+100=130), 20 (+0=20), 10 (+0=10)]
        # article_30 is NOT skipped and article_40 is NOT duplicated on page 2
        expect(page2_ids).to eq([article_30.id, article_20.id, low_score_article.id])
        expect(page1_ids & page2_ids).to be_empty

        # 2) Page size straddling the window boundary (page_size=2 across window_size=3)
        straddle_pages = (1..3).flat_map do |page_num|
          paged = described_class.new(user: user, number_of_articles: 2, page: page_num, feed_config: feed_config)
          allow(paged).to receive(:shuffle_top_five_if_recent) { |articles| articles }
          paged.default_home_feed.map(&:id)
        end

        expect(straddle_pages).to eq(page1_ids + page2_ids)
      end

      it "bypasses candidate subqueries when semantic or non-semantic weights are zero", :aggregate_failures do
        feed_config.semantic_similarity_weight = 0.0
        feed_config.semantic_candidate_limit = 450

        executed_sql = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          executed_sql << payload[:sql] if payload[:sql].include?("computed_score")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          feed.default_home_feed.to_a
        end

        expect(executed_sql.first).not_to include('AND "articles"."id" IN (SELECT "articles"."id" FROM "articles"')
        expect(executed_sql.first).not_to include("articles.semantic_embedding <=>")

        FeedConfig.new.attributes.each_key do |attr|
          feed_config[attr] = 0.0 if attr.ends_with?("_weight") || attr.ends_with?("_rate")
        end
        feed_config.semantic_similarity_weight = 50.0

        allow(feed).to receive(:shuffle_top_five_if_recent) { |articles| articles }
        executed_sql = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          executed_sql << payload[:sql] if payload[:sql].include?("computed_score")
        end

        result = nil
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          result = feed.default_home_feed.to_a
        end

        expect(executed_sql.first).not_to include('AND "articles"."id" IN (SELECT "articles"."id" FROM "articles"')
        expect(executed_sql.first).to include("articles.semantic_embedding <=>")
        expect(result.first).to eq(medium_score_article)
      end
    end
  end

  describe "published_at diversity interleaving" do
    before do
      allow(Settings::UserExperience).to receive(:feed_lookback_days).and_return(10)
    end

    context "with a full lookback window" do
      let!(:mid_age_cluster) { Array.new(4) { |i| create_feed_article(score: 95 - i, days_ago: 5) } }
      let!(:older_lookback_article) { create_feed_article(score: 85, days_ago: 8) }
      let!(:brand_new_article) { create_feed_article(score: 84, days_ago: 2.0 / 24) }

      it "surfaces fresh and older lookback articles and preserves score order when zero", :aggregate_failures do
        feed_config.published_at_diversity_weight = 10.0

        result = feed.default_home_feed.to_a
        last_mid_idx = result.index(mid_age_cluster.last)

        expect(result.index(older_lookback_article)).to be < last_mid_idx
        expect(result.index(brand_new_article)).to be < last_mid_idx

        feed_config.published_at_diversity_weight = 0.0

        result = feed.default_home_feed.to_a
        # older_lookback_article is > 7 days old, so shuffle_top_five_if_recent is skipped.
        expect(result).to eq(mid_age_cluster + [older_lookback_article, brand_new_article])
      end
    end

    context "when every candidate is under a week old (top-five shuffle active)" do
      # 144h per-config window: 72h is the midpoint, 130h is the older edge.
      let!(:mid_age_cluster) { Array.new(4) { |i| create_feed_article(score: 95 - i, days_ago: 3) } }
      let!(:older_lookback_article) { create_feed_article(score: 85, days_ago: 130.0 / 24) }
      let!(:brand_new_article) { create_feed_article(score: 84, days_ago: 1.0 / 24) }

      before do
        feed_config.feed_lookback_hours = 144
        feed_config.shuffle_weight = 0.0
        # Make the "random" top-five shuffle deterministic and adversarial.
        allow_any_instance_of(Array).to receive(:shuffle, &:reverse)
      end

      it "applies age-bucket interleaving after shuffle and keeps shuffle when disabled", :aggregate_failures do
        feed_config.published_at_diversity_weight = 10.0

        top_three = feed.default_home_feed.to_a.first(3)

        expect(top_three).to include(older_lookback_article, brand_new_article)

        feed_config.published_at_diversity_weight = 0.0

        result = feed.default_home_feed.to_a

        expect(result.first(5)).to eq((mid_age_cluster + [older_lookback_article]).reverse)
      end
    end
  end
end
# rubocop:enable Layout/TrailingWhitespace, Style/Send, Style/TrailingCommaInArguments, RSpec/NestedGroups, Rails/DurationArithmetic, RSpec/LeadingSubject, RSpec/MessageSpies, RSpec/SubjectStub, Layout/ArgumentAlignment, RSpec/AnyInstance, Style/CollectionMethods, Style/SlicingWithRange, Style/TrailingCommaInArrayLiteral
