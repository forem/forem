require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::LargeForemExperimental, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:second_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:feed) { described_class.new(user: user, number_of_articles: 100, page: 1) }
  let(:article) do
    create(:article, :past, past_published_at: 1.week.ago, user: user, main_image: "https://example.com/article.png")
  end
  let(:hot_story) do
    create(:article, :past, hotness_score: 1000, score: 1000, past_published_at: 3.hours.ago, user: second_user,
                            main_image: "https://example.com/hot.png")
  end
  let(:old_story) { create(:article, :past, past_published_at: 3.days.ago, user: user) }
  let(:low_scoring_article) { create(:article, score: -1000, user: user) }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:user] ||= user unless options.key?(:user_id)
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  describe "#featured_story_and_default_home_feed" do
    let_it_be(:article) do
      create(:article, :past, past_published_at: 1.week.ago, user: user,
                              main_image: "https://example.com/article.png", with_tags: false)
    end
    let_it_be(:hot_story, refind: true) do
      create(:article, :past, hotness_score: 1000, score: 1000, past_published_at: 3.hours.ago,
                              user: second_user, main_image: "https://example.com/hot.png", with_tags: false)
    end
    let_it_be(:old_story) do
      create(:article, :past, past_published_at: 3.days.ago, user: user, with_tags: false, with_main_image: false)
    end
    let_it_be(:low_scoring_article) do
      create(:article, score: -1000, user: user, with_tags: false, with_main_image: false)
    end

    before do
      allow(Settings::UserExperience).to receive(:home_feed_minimum_score).and_return(0)
    end

    it "returns a featured article and applies score, favorite, and featured rules", :aggregate_failures do
      min_score_article = create(:article, score: 0, user: user)
      favorited_low_score_article = create(:article, score: -100, favorited_by_user: second_user,
                                                     favorited_at: Time.current, user: user)
      featured_low_score_article = create(:article, score: -100, featured: true, user: user)

      featured_story, stories = feed.featured_story_and_default_home_feed

      expect(stories).to be_a(Array)
      expect(featured_story).to eq(hot_story)
      expect(stories).not_to include(low_scoring_article)
      expect(stories).to include(min_score_article, favorited_low_score_article, featured_low_score_article)
    end

    context "when user logged in" do
      it "includes published stories and excludes blocked authors from featured selection", :aggregate_failures do
        _featured_story, stories = feed.featured_story_and_default_home_feed(user_signed_in: true)
        expect(stories).to include(old_story, article, hot_story)

        create(:user_block, blocker: user, blocked: second_user, config: "default")
        blocked_result = feed.featured_story_and_default_home_feed(user_signed_in: true)
        expect(blocked_result).not_to include(hot_story)
      end
    end

    it "defers comment loading and avoids subforem queries for signed-in and signed-out feeds", :aggregate_failures do
      subforem = create(:subforem)
      hot_story.update_column(:subforem_id, subforem.id)
      create(:comment, commentable: hot_story, user: user, score: 20)
      RequestStore.store[:subforem_id] = subforem.id

      [true, false].each do |signed_in|
        comment_queries = []
        subforem_queries = []
        callback = lambda do |*, payload|
          comment_queries << payload[:sql] if payload[:sql].include?('FROM "comments"')
          subforem_queries << payload[:sql] if payload[:sql].include?('"subforems"')
        end

        result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          feed.featured_story_and_default_home_feed(user_signed_in: signed_in)
        end

        expect(result.second).to include(hot_story)
        expect(comment_queries).to be_empty
        expect(subforem_queries).to be_empty
      end
    ensure
      RequestStore.store.delete(:subforem_id)
    end

    it "ranks articles by default and when ranking is true, and skips ranking when false", :aggregate_failures do
      allow(feed).to receive(:rank_and_sort_articles).and_call_original

      feed.featured_story_and_default_home_feed(ranking: false)
      expect(feed).not_to have_received(:rank_and_sort_articles)

      feed.featured_story_and_default_home_feed(ranking: true)
      expect(feed).to have_received(:rank_and_sort_articles).once

      feed.featured_story_and_default_home_feed
      expect(feed).to have_received(:rank_and_sort_articles).twice
    end
  end

  describe "#default_home_feed" do
    let_it_be(:old_story) do
      create(:article, :past, past_published_at: 3.days.ago, user: user, with_tags: false, with_main_image: false)
    end

    it "returns eligible stories for both signed-out and signed-in users", :aggregate_failures do
      article
      low_scoring_article
      new_story = create(:article, :past, past_published_at: 10.minutes.ago, score: 10, user: user)

      signed_out_stories = feed.default_home_feed(user_signed_in: false)
      expect(signed_out_stories).to be_a(Array)
      expect(signed_out_stories.first).to be_a(Article)
      expect(signed_out_stories).not_to include(low_scoring_article)

      signed_in_stories = feed.default_home_feed(user_signed_in: true)
      expect(signed_in_stories).to include(old_story, new_story)
    end

    context "when experiment is running" do
      it "works with every variant" do
        # Basic test to see that these all work.
        %i[base
           base_with_more_articles
           only_followed_tags
           top_articles_since_last_pageview_3_days_max
           top_articles_since_last_pageview_7_days_max
           combination_only_tags_followed_and_top_max_7_days].each do |experiment|
          create(:field_test_membership,
                 experiment: experiment, variant: "base", participant_id: user.id)
          stories = feed.default_home_feed(user_signed_in: true)
          expect(stories.size).to be > 0
        end
      end
    end
  end

  describe "more_comments_minimal_weight_randomized" do
    it "returns articles" do
      old_story
      new_story = create(:article, :past, past_published_at: 10.minutes.ago, score: 10, user: user)
      stories = feed.more_comments_minimal_weight_randomized
      expect(stories).to include(old_story)
      expect(stories).to include(new_story)
    end
  end

  describe "#rank_and_sort_articles" do
    let(:user) { build_stubbed(:user, :without_profile, profile_image: nil) }
    let(:article1) { build_stubbed(:article, user: user, with_tags: false, with_main_image: false) }
    let(:article2) { build_stubbed(:article, user: user, with_tags: false, with_main_image: false) }
    let(:article3) { build_stubbed(:article, user: user, with_tags: false, with_main_image: false) }
    let(:articles) { [article1, article2, article3] }

    context "when number of articles specified" do
      let(:feed) { described_class.new(number_of_articles: 1) }

      it "only returns the requested number of articles" do
        expect(feed.rank_and_sort_articles(articles).size).to eq 1
      end
    end

    it "returns articles in scored order" do
      allow(feed).to receive(:score_single_article).with(article1).and_return(1)
      allow(feed).to receive(:score_single_article).with(article2).and_return(2)
      allow(feed).to receive(:score_single_article).with(article3).and_return(3)

      expect(feed.rank_and_sort_articles(articles)).to eq [article3, article2, article1]
    end
  end

  describe ".globally_hot_articles" do
    let(:globally_hot_articles) { feed.globally_hot_articles(true).second }

    it "returns hot recent stories" do
      recently_published_article = create(:article, :past, past_published_at: 3.hours.ago, user: user)
      expect(globally_hot_articles).not_to be_empty
      expect(globally_hot_articles).to include(recently_published_article)
    end

    context "when low number of hot stories and no recently published articles" do
      before do
        create(:article, :past, hotness_score: 1000, score: 1000, past_published_at: 3.hours.ago, user: user)
      end

      # This test handles a situation in which there are a low number of hot or new stories, and the user is logged in.
      # Previously the offset factor could result in zero stories being returned sometimes.

      # We manually called `feed.globally_hot_articles` here because `let` caches it!
      it "still returns articles" do
        empty_feed = false
        5.times do
          if feed.globally_hot_articles(true).second.empty?
            empty_feed = true
            break
          end
        end
        expect(empty_feed).to be false
      end
    end

    context "when no hot stories or recently published articles" do
      before do
        create(:article, :past, hotness_score: 0, score: 0, past_published_at: 3.days.ago, user: user)
      end

      it "still returns articles" do
        expect(globally_hot_articles).not_to be_empty
      end
    end

    it "avoids querying reactions while still exposing public_reaction_categories", :aggregate_failures do
      create(:reaction, reactable: hot_story, user: user, category: "like")

      [true, false].each do |signed_in|
        reaction_queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          reaction_queries << payload[:sql] if payload[:sql].include?('"reactions"')
        end

        stories = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          feed.globally_hot_articles(signed_in).second.to_a
        end

        expect(reaction_queries).to be_empty
        next if signed_in

        story = stories.detect { |result| result.id == hot_story.id }
        expect(story.public_reaction_categories.map(&:slug)).to eq([:like])
      end
    end
  end

  describe "AI disclosure preferences" do
    it "filters out fully autonomous articles only when hide_fully_autonomous is enabled", :aggregate_failures do
      no_ai_article = create(:article, :past, past_published_at: 1.hour.ago, ai_disclosure_level: :no_ai, user: user)
      autonomous_article = create(:article, :past, past_published_at: 1.hour.ago,
                                                   ai_disclosure_level: :fully_autonomous, user: user)

      user.setting.update!(feed_ai_preference: :hide_fully_autonomous)
      _featured, hidden_stories = feed.globally_hot_articles(true)
      expect(hidden_stories).to include(no_ai_article)
      expect(hidden_stories).not_to include(autonomous_article)

      user.setting.update!(feed_ai_preference: :show_all)
      _featured, all_stories = feed.globally_hot_articles(true)
      expect(all_stories).to include(no_ai_article, autonomous_article)
    end
  end
end
