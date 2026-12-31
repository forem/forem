require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::ArticleScoreCalculatorForUser, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:organization) { create(:organization) }
  let(:article) { build_stubbed(:article) }
  let(:applicator) { described_class.new(user: user) }

  def build_stubbed(*args, **options)
    super(*args, **options.reverse_merge(user: author, with_tags: false, with_main_image: false))
  end

  describe "#score_followed_user" do
    context "when article is written by a followed user" do
      before { user.follow(article.user) }

      it "returns a score of 1" do
        expect(applicator.score_followed_user(article)).to eq 1
      end
    end

    context "when article is not written by a followed user" do
      it "returns a score of 0" do
        expect(applicator.score_followed_user(article)).to eq 0
      end
    end
  end

  describe "#score_followed_organization" do
    let(:article) { build_stubbed(:article, organization: organization) }

    context "when article is from a followed organization" do
      before { user.follow(organization) }

      it "returns a score of 1" do
        expect(applicator.score_followed_organization(article)).to eq 1
      end
    end

    context "when article is not from a followed organization" do
      it "returns a score of 0" do
        expect(applicator.score_followed_organization(article)).to eq 0
      end
    end

    context "when article has no organization" do
      let(:article) { build_stubbed(:article, organization: nil) }

      it "returns a score of 0" do
        expect(applicator.score_followed_organization(article)).to eq 0
      end
    end
  end

  describe "#score_followed_tags" do
    let_it_be(:tag) { create(:tag) }
    let_it_be(:unfollowed_tag) { create(:tag) }

    context "when article includes a followed tag" do
      let(:article) { build_stubbed(:article, cached_tag_list: tag.name) }

      before do
        user.follow(tag)
        user.save
        user.follows.last.update(explicit_points: 2)
      end

      it "returns the followed tag point value" do
        expect(applicator.score_followed_tags(article)).to eq 2
      end
    end

    context "when article includes multiple followed tags" do
      let_it_be(:tag2) { create(:tag) }
      let(:article) { build_stubbed(:article, cached_tag_list: "#{tag.name}, #{tag2.name}") }

      before do
        user.follow(tag)
        user.follow(tag2)
        user.save
        user.follows.each { |follow| follow.update(explicit_points: 2) }
      end

      it "returns the sum of followed tag point values" do
        expect(applicator.score_followed_tags(article)).to eq 4
      end
    end

    context "when article includes an unfollowed tag" do
      let(:article) { build_stubbed(:article, cached_tag_list: "#{tag.name}, #{unfollowed_tag.name}") }

      before do
        user.follow(tag)
        user.save
      end

      it "doesn't score the unfollowed tag" do
        expect(applicator.score_followed_tags(article)).to eq 1
      end
    end

    context "when article doesn't include any followed tags" do
      let(:article) { build_stubbed(:article, cached_tag_list: unfollowed_tag.name) }

      it "returns 0" do
        expect(applicator.score_followed_tags(article)).to eq 0
      end
    end

    context "when user doesn't follow any tags" do
      it "returns 0" do
        expect(user.cached_followed_tag_names).to be_empty
        expect(applicator.score_followed_tags(article)).to eq 0
      end
    end
  end

  describe "#score_experience_level" do
    let(:article) { build_stubbed(:article, experience_level_rating: 7) }

    context "when user has a further experience level" do
      before do
        user.setting.update(experience_level: 1)
      end

      it "returns negative of (absolute value of the difference between article and user experience) divided by 2" do
        expect(applicator.score_experience_level(article)).to eq(-3)
      end

      it "returns proper negative when fractional" do
        article.experience_level_rating = 8
        expect(applicator.score_experience_level(article)).to eq(-3.5)
      end
    end

    context "when user has a closer experience level" do
      before do
        user.setting.update(experience_level: 9)
      end

      it "returns negative of (absolute value of the difference between article and user experience) divided by 2" do
        expect(applicator.score_experience_level(article)).to eq(-1)
      end
    end

    context "when the user does not have an experience level set" do
      before do
        user.setting.update(experience_level: nil)
      end

      it "uses a value of 5 for user experience level" do
        expect(applicator.score_experience_level(article)).to eq(-1)
      end
    end
  end

  describe "#score_comments" do
    let(:applicator) { described_class.new(user: user, config: { comment_weight: 1 }) }
    let(:article) { build_stubbed(:article, comments_count: 0) }
    let(:article_with_one_comment) { build_stubbed(:article, comments_count: 1) }
    let(:article_with_five_comments) { build_stubbed(:article, comments_count: 5) }

    context "when comment_weight is default of 0" do
      it "returns 0 for uncommented articles" do
        expect(applicator.score_comments(article)).to eq(0)
      end

      it "returns a multiple of the parameterized weight for articles with comments" do
        expect(article_with_five_comments.comments_count).to eq(5)
        expect(applicator.score_comments(article_with_five_comments)).to eq(5)
      end
    end

    context "when comment_weight is higher than 0" do
      before { applicator.instance_variable_set(:@comment_weight, 2) }

      it "returns 0 for uncommented articles" do
        expect(applicator.score_comments(article)).to eq(0)
      end

      it "returns a non-zero score for commented upon articles" do
        expect(applicator.score_comments(article_with_one_comment)).to be > 0
      end

      it "scores article with more comments high than others" do
        expect(applicator.score_comments(article_with_five_comments))
          .to be > applicator.score_comments(article_with_one_comment)
      end
    end
  end

  describe "#score_ai_disclosure" do
    let(:not_disclosed_article) { build_stubbed(:article, ai_disclosure_level: :not_disclosed) }
    let(:no_ai_article) { build_stubbed(:article, ai_disclosure_level: :no_ai) }
    let(:some_ai_article) { build_stubbed(:article, ai_disclosure_level: :some_ai) }
    let(:fully_autonomous_article) { build_stubbed(:article, ai_disclosure_level: :fully_autonomous) }

    context "when user has show_all preference" do
      before { user.setting.update(feed_ai_preference: :show_all) }

      it "returns 0 for all articles" do
        expect(applicator.score_ai_disclosure(not_disclosed_article)).to eq(0)
        expect(applicator.score_ai_disclosure(no_ai_article)).to eq(0)
        expect(applicator.score_ai_disclosure(some_ai_article)).to eq(0)
        expect(applicator.score_ai_disclosure(fully_autonomous_article)).to eq(0)
      end
    end

    context "when user has minimize_ai preference" do
      before { user.setting.update(feed_ai_preference: :minimize_ai) }

      it "penalizes some_ai and fully_autonomous articles" do
        expect(applicator.score_ai_disclosure(not_disclosed_article)).to eq(0)
        expect(applicator.score_ai_disclosure(no_ai_article)).to eq(0)
        expect(applicator.score_ai_disclosure(some_ai_article)).to eq(-10)
        expect(applicator.score_ai_disclosure(fully_autonomous_article)).to eq(-25)
      end
    end

    context "when user has hide_fully_autonomous preference" do
      before { user.setting.update(feed_ai_preference: :hide_fully_autonomous) }

      it "penalizes some_ai articles" do
        expect(applicator.score_ai_disclosure(not_disclosed_article)).to eq(0)
        expect(applicator.score_ai_disclosure(no_ai_article)).to eq(0)
        expect(applicator.score_ai_disclosure(some_ai_article)).to eq(-10)
      end
    end

    context "when user is nil" do
      let(:applicator) { described_class.new(user: nil) }

      it "returns 0" do
        expect(applicator.score_ai_disclosure(some_ai_article)).to eq(0)
      end
    end
  end
end
