require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable Rails/PluckId
# This spec uses `pluck` on an array of hashes, but Rubocop can't tell the difference.
RSpec.describe Search::Article, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:user] = author unless options.key?(:user) || options.key?(:user_id)
      options[:with_main_image] = false unless options.key?(:with_main_image)
      options[:with_tags] = false unless options.key?(:tags) || options.key?(:tag_list) || options.key?(:with_tags)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if name == :article

    super
  end
  describe "::search_documents" do
    it "returns an empty result if there are no articles" do
      expect(described_class.search_documents).to be_empty
    end

    it "does not return unpublished articles" do
      article = create(:article, published: false)

      expect(described_class.search_documents.pluck(:id)).not_to include(article.id)
    end

    it "returns published articles" do
      article = create(:article)

      expect(described_class.search_documents.pluck(:id)).to include(article.id)
    end

    it "excludes negative-score articles on global search with and without a search term", :aggregate_failures do
      positive_article = create(:article, title: "Global Visibility Post", score: 0)
      negative_article = create(:article, title: "Global Visibility Low Score", score: -1)

      expect(described_class.search_documents.pluck(:id)).to include(positive_article.id)
      expect(described_class.search_documents.pluck(:id)).not_to include(negative_article.id)

      term_ids = described_class.search_documents(term: "Visibility").pluck(:id)
      expect(term_ids).to include(positive_article.id)
      expect(term_ids).not_to include(negative_article.id)
    end

    context "when describing the result format" do
      it "does not include a highlight attribute" do
        create(:article)

        expect(described_class.search_documents.first.key?(:highlight)).to be(false)
      end
    end

    context "when filtering by user_id" do
      let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
      let_it_be(:spam_user) { create(:user, :spam, :without_profile, profile_image: nil) }

      it "returns articles belonging to a specific user", :aggregate_failures do
        articles = create_list(:article, 2, user: user)
        article = create(:article)

        results = described_class.search_documents(user_id: user.id).pluck(:id)
        expect(results).not_to include(article.id)
        expect(results).to match_array(articles.pluck(:id))
      end

      it "returns negative-score posts for a non-spam user with and without a search term", :aggregate_failures do
        negative_article = create(:article, user: user, title: "Deep Debugging Notes", score: -295)
        positive_article = create(:article, user: user, title: "Deep Debugging Guide", score: 5)

        unfiltered_ids = described_class.search_documents(user_id: user.id).pluck(:id)
        expect(unfiltered_ids).to contain_exactly(negative_article.id, positive_article.id)

        term_ids = described_class.search_documents(user_id: user.id, term: "Debugging").pluck(:id)
        expect(term_ids).to contain_exactly(negative_article.id, positive_article.id)
      end

      it "excludes spam-role author posts with and without a search term", :aggregate_failures do
        create(:article, user: spam_user, title: "Spammy Promo Negative", score: -500)
        create(:article, user: spam_user, title: "Spammy Promo Positive", score: 10)

        expect(described_class.search_documents(user_id: spam_user.id)).to be_empty
        expect(described_class.search_documents(user_id: spam_user.id, term: "Spammy")).to be_empty
      end

      it "keeps score >= 0 when tagged is true without filtering untagged keyword matches", :aggregate_failures do
        tagged_positive = create(:article, user: user, title: "Rubyist Guide", tags: "ruby", score: 0)
        tagged_negative = create(:article, user: user, title: "Rubyist Notes", tags: "ruby", score: -1)
        untagged_match = create(:article, user: user, title: "Rubyist Untagged", with_tags: false, score: 2)

        expect(
          described_class.search_documents(user_id: user.id, term: "Rubyist", tagged: true).pluck(:id),
        ).to contain_exactly(tagged_positive.id, untagged_match.id)
        expect(
          described_class.search_documents(user_id: user.id, tagged: true).pluck(:id),
        ).to contain_exactly(tagged_positive.id, untagged_match.id)
        expect(
          described_class.search_documents(user_id: user.id, term: "Rubyist").pluck(:id),
        ).to contain_exactly(tagged_positive.id, tagged_negative.id, untagged_match.id)
      end
    end

    context "when searching for a term" do
      let_it_be(:article, refind: true) do
        create(:article, user: author, with_tags: false, with_main_image: false)
      end

      it "matches against the article's body_markdown", :aggregate_failures do
        article.update_columns(body_markdown: "Life of the party")

        result = described_class.search_documents(term: "part").first
        expect(result[:path]).to eq(article.path)

        results = described_class.search_documents(term: "fiesta")
        expect(results).to be_empty
      end

      it "matches against the article's title", :aggregate_failures do
        article.update_columns(title: "Life of the party")

        result = described_class.search_documents(term: "part").first
        expect(result[:path]).to eq(article.path)

        results = described_class.search_documents(term: "fiesta")
        expect(results).to be_empty
      end

      it "matches against the article's tags", :aggregate_failures do
        article.update_columns(cached_tag_list: "javascript, beginners, ruby")

        result = described_class.search_documents(term: "beginner").first
        expect(result[:path]).to eq(article.path)

        results = described_class.search_documents(term: "newbie")
        expect(results).to be_empty
      end

      it "matches against the article's organization's name", :aggregate_failures do
        article.organization = create(:organization, name: "ACME corp")
        article.save!

        result = described_class.search_documents(term: "ACME").first
        expect(result[:path]).to eq(article.path)

        results = described_class.search_documents(term: "ECMA")
        expect(results).to be_empty
      end

      it "matches against the article's user's name", :aggregate_failures do
        result = described_class.search_documents(term: article.user_name.first(3)).first
        expect(result[:path]).to eq(article.path)

        results = described_class.search_documents(term: "notaname")
        expect(results).to be_empty
      end

      it "matches against the article's user's username", :aggregate_failures do
        result = described_class.search_documents(term: article.user_username.first(3)).first
        expect(result[:path]).to eq(article.path)

        results = described_class.search_documents(term: "notausername")
        expect(results).to be_empty
      end
    end

    context "when sorting" do
      it "sorts by title, tags, body ranking by default with a search term", :aggregate_failures do
        article_body = create(:article)
        article_body.update_columns(body_markdown: "The Other Side of Silence Impedit consequatur")
        article_tag = create(:article, tags: "consequatur")
        article_title = create(:article, title: "The Other Side of Silence Impedit consequatur")

        results = described_class.search_documents(term: "consequatur")
        expect(results.pluck(:id)).to eq([article_title.id, article_tag.id, article_body.id])
      end

      it "sorts by 'hotness_score' and 'comments_count' in descending order without a search term" do
        article1, article2, article3 = create_list(:article, 3)

        article1.update_columns(hotness_score: 10, comments_count: 10)
        article2.update_columns(hotness_score: 10, comments_count: 11)
        article3.update_columns(hotness_score: 9, comments_count: 20)

        results = described_class.search_documents
        expect(results.pluck(:id)).to eq([article2.id, article1.id, article3.id])
      end

      it "supports sorting by published_at in ascending and descending order with a search term", :aggregate_failures do
        article1 = create(:article, tags: "ruby")
        article2 = create(:article, :past, tags: "ruby", past_published_at: 1.week.ago)

        results = described_class.search_documents(term: "ruby", sort_by: :published_at, sort_direction: :asc)
        expect(results.pluck(:id)).to eq([article2.id, article1.id])

        results = described_class.search_documents(term: "ruby", sort_by: :published_at, sort_direction: :desc)
        expect(results.pluck(:id)).to eq([article1.id, article2.id])
      end

      it "uses expression-wrapped ORDER BY with a search term and sort_by to prevent B-tree index scan traps",
         :aggregate_failures do
        sql_queries = []
        callback = lambda do |*, payload|
          sql_queries << payload[:sql] if payload[:sql].include?("reading_list_document @@")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.search_documents(term: "ruby", sort_by: :published_at, sort_direction: :desc)
          described_class.search_documents(term: "ruby", sort_by: :hotness_score, sort_direction: :desc)
        end

        expect(sql_queries.first).to include("(articles.published_at + INTERVAL '0 seconds') DESC")
        expect(sql_queries.first).not_to include("ts_rank")
        expect(sql_queries.second).to include("(articles.hotness_score + 0) DESC, articles.comments_count DESC")
        expect(sql_queries.second).not_to include("ts_rank")
      end

      it "supports sorting by published_at in ascending and descending order without a search term",
         :aggregate_failures do
        article1 = create(:article)
        article2 = create(:article, :past, past_published_at: 1.week.ago)

        results = described_class.search_documents(sort_by: :published_at, sort_direction: :asc)
        expect(results.pluck(:id)).to eq([article2.id, article1.id])

        results = described_class.search_documents(sort_by: :published_at, sort_direction: :desc)
        expect(results.pluck(:id)).to eq([article1.id, article2.id])
      end
    end

    context "when paginating" do
      before_all { create_list(:article, 2, user: author, with_tags: false, with_main_image: false) }

      it "returns no items when out of pagination bounds" do
        result = described_class.search_documents(page: 99)
        expect(result).to be_empty
      end

      it "returns paginated items", :aggregate_failures do
        result = described_class.search_documents(page: 0, per_page: 1)
        expect(result.length).to eq(1)

        result = described_class.search_documents(page: 1, per_page: 1)
        expect(result.length).to eq(1)
      end
    end
  end
end

# rubocop:enable Rails/PluckId
