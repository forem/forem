require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe PinnedArticle do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }

  describe ".exists?" do
    it "returns false if there is no pinned article" do
      Settings::General.feed_pinned_article_id = nil

      expect(described_class.exists?).to be(false)
    end

    it "returns false if the pinned article has been unpublished" do
      Settings::General.feed_pinned_article_id = article.id

      article.update_columns(published: false)

      expect(described_class.exists?).to be(false)
    end

    it "returns false if the pinned article has been deleted" do
      Settings::General.feed_pinned_article_id = article.id

      article.destroy

      expect(described_class.exists?).to be(false)
    end

    it "returns true if there is a pinned article" do
      Settings::General.feed_pinned_article_id = article.id

      expect(described_class.exists?).to be(true)
    end
  end

  describe ".id" do
    it "returns nil if there is no pinned article" do
      Settings::General.feed_pinned_article_id = nil

      expect(described_class.id).to be_nil
    end

    it "returns nil if the pinned article has been unpublished" do
      Settings::General.feed_pinned_article_id = article.id

      article.update_columns(published: false)

      expect(described_class.id).to be_nil
    end

    it "returns nil if the pinned article has been deleted" do
      Settings::General.feed_pinned_article_id = article.id

      article.destroy

      expect(described_class.id).to be_nil
    end

    it "returns the id of the pinned article" do
      Settings::General.feed_pinned_article_id = article.id

      expect(described_class.id).to eq(article.id)
    end
  end

  describe ".get" do
    it "returns nil if there is no pinned article" do
      Settings::General.feed_pinned_article_id = nil

      expect(described_class.get).to be_nil
    end

    it "returns nil if the pinned article has been unpublished" do
      Settings::General.feed_pinned_article_id = article.id

      article.update_columns(published: false)

      expect(described_class.get).to be_nil
    end

    it "returns nil if the pinned article has been deleted" do
      Settings::General.feed_pinned_article_id = article.id

      article.destroy

      expect(described_class.get).to be_nil
    end

    it "returns the pinned article without hydrating TOASTed body or embedding columns", :aggregate_failures do
      Settings::General.feed_pinned_article_id = article.id

      result = described_class.get
      expect(result.id).to eq(article.id)
      expect(result.has_attribute?(:body_markdown)).to be(false)
      expect(result.has_attribute?(:body_html)).to be(false)
      expect(result.has_attribute?(:semantic_embedding)).to be(false)
    end
  end

  context "when no article is pinned" do
    it "skips the site_configs lookup in .id and .get" do
      Settings::General.feed_pinned_article_id = nil
      Settings::General.feed_pinned_article_id # warm the request-cached settings

      lookups = []
      callback = lambda do |*, payload|
        lookups << payload[:sql] if payload[:sql].to_s.include?('"site_configs"."var" =')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        expect(described_class.id).to be_nil
        expect(described_class.get).to be_nil
      end

      expect(lookups).to be_empty
    end
  end

  describe ".set" do
    it "sets the pinned article" do
      expect(Settings::General.feed_pinned_article_id).to be_nil

      described_class.set(article)

      expect(Settings::General.feed_pinned_article_id).to eq(article.id)
    end

    it "overwrites the current pinned article" do
      Settings::General.feed_pinned_article_id = article.id

      another_article = create(:article, user: author, with_tags: false, with_main_image: false)
      described_class.set(another_article)

      expect(Settings::General.feed_pinned_article_id).to eq(another_article.id)
    end
  end

  describe ".remove" do
    it "works even if there is no pinned article" do
      Settings::General.feed_pinned_article_id = nil

      described_class.remove

      expect(Settings::General.feed_pinned_article_id).to be_nil
    end

    it "removes the currently pinned article" do
      Settings::General.feed_pinned_article_id = article.id

      described_class.remove

      expect(Settings::General.feed_pinned_article_id).to be_nil
    end
  end
end
