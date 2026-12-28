require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::Basic, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:unique_tag_name) { "foo" }
  let_it_be(:default_author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:second_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:old_story_author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:reactor) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article) { create(:article, hotness_score: 10) }
  let_it_be(:hot_story) do
    create(:article, :past, hotness_score: 1000, score: 1000, past_published_at: 3.hours.ago, user_id: second_user.id)
  end
  let_it_be(:old_story) do
    create(:article, :past, user: old_story_author, hotness_score: 500, past_published_at: 3.days.ago,
                            tags: unique_tag_name)
  end
  let_it_be(:low_scoring_article) { create(:article, score: -1000) }
  let_it_be(:month_old_story) { create(:article, :past, past_published_at: 1.month.ago) }

  let(:feed) { described_class.new(user: user, number_of_articles: 100, page: 1) }

  def create(name, *traits, **options)
    if name == :article
      options[:user] ||= default_author unless options.key?(:user_id)
      options[:with_main_image] = false
      options[:with_tags] = false unless options.key?(:tags)
    end
    super
  end

  context "without a user" do
    let(:user) { nil }

    it "returns articles with score above 0 in order of hotness score without querying reactions or comments",
       :aggregate_failures do
      create(:reaction, user: reactor, reactable: hot_story, category: "like")
      create(:comment, user: reactor, commentable: hot_story, score: 20)
      reaction_queries = []
      comment_queries = []
      callback = lambda do |*, payload|
        reaction_queries << payload[:sql] if payload[:sql].include?('"reactions"')
        comment_queries << payload[:sql] if payload[:sql].include?('FROM "comments"')
      end

      result = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { feed.feed.to_a }

      expect(result.first).to eq hot_story
      expect(result.second).to eq old_story
      expect(result.third).to eq article
      expect(result).not_to include(low_scoring_article)
      expect(reaction_queries).to be_empty
      expect(comment_queries).to be_empty
    end
  end

  context "with a user" do
    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }

    it "returns articles with score above 0 sorted by user preference scores", :aggregate_failures do
      user.follow(old_story.user)
      old_story_tag = Tag.find_by(name: unique_tag_name)
      user.follow(old_story_tag)

      result = feed.feed
      expect(result.first).to eq old_story
      expect(result.second).to eq hot_story
      expect(result.third).to eq article
      expect(result).not_to include(low_scoring_article)
    end

    it "does not load blocked authors' articles or articles with tags the user has hidden", :aggregate_failures do
      hidden = create(:article, tags: "notme")
      visible = create(:article, tags: "surewhynot")
      antitag = ActsAsTaggableOn::Tag.find_by(name: "notme") || create(:tag, name: "notme")
      user.follows_by_type("ActsAsTaggableOn::Tag").create!(followable: antitag, explicit_points: -5.0)
      create(:user_block, blocker: user, blocked: second_user, config: "default")

      result = feed.feed
      expect(result).not_to include(hot_story)
      expect(result).not_to include(hidden)
      expect(result).to include(visible, old_story, article)
    end

    it "applies each AI disclosure feed preference", :aggregate_failures do
      no_ai_post = create(:article, hotness_score: 50, ai_disclosure_level: :no_ai)
      some_ai_post = create(:article, hotness_score: 50, ai_disclosure_level: :some_ai)
      autonomous_post = create(:article, hotness_score: 50, ai_disclosure_level: :fully_autonomous)
      feed_for = lambda do |preference|
        user.setting.update!(feed_ai_preference: preference)
        described_class.new(user: user, number_of_articles: 100, page: 1).feed
      end

      expect(feed_for.call(:show_all)).to include(no_ai_post, some_ai_post, autonomous_post)

      minimized = feed_for.call(:minimize_ai)
      expect(minimized.index(no_ai_post)).to be < minimized.index(some_ai_post)
      expect(minimized.index(some_ai_post)).to be < minimized.index(autonomous_post)

      hidden_autonomous = feed_for.call(:hide_fully_autonomous)
      expect(hidden_autonomous).to include(no_ai_post, some_ai_post)
      expect(hidden_autonomous).not_to include(autonomous_post)
    end
  end
end
