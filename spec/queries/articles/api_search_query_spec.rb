require "rails_helper"

RSpec.describe Articles::ApiSearchQuery, type: :query do
  let(:user) { create(:user, name: "Jane Doe") }

  before do
    create(:article, user: user, published: false)
    create(:article, user: user, title: "Top ten Interview tips")
    create(:article, user: user, title: "Top ten Ruby tips")
    create(:article, user: user, title: "Frontend Frameworks")
    create(:article, user: user)
  end

  context "when there is no query parameter" do
    it "shows all published and approved articles" do
      articles = described_class.call({})
      # The one not included has publiched set to false.
      expect(articles.count).to eq(4)
    end

    it "breaks hotness_score ties by id for a stable order across requests" do
      tied = Article.where(title: ["Top ten Interview tips", "Top ten Ruby tips"]).order(:id).to_a
      tied.each { |article| article.update_columns(hotness_score: 50) }

      results = described_class.call({}).to_a

      expect(results.first(2).map(&:id)).to eq(tied.map(&:id))
    end
  end

  context "when there is a query parameter" do
    it "shows articles that match that query" do
      articles = described_class.call({ q: "ruby" })
      expect(articles.count).to eq(1)
    end

    it "does not show article if below minimum index" do
      Settings::UserExperience.index_minimum_score = 10_000
      articles = described_class.call({ q: "ruby" })
      expect(articles.count).to eq(0)
      Settings::UserExperience.index_minimum_score = 0
    end

    it "orders matching articles by hotness_score expression without computing ts_rank or walking the B-tree index",
       :aggregate_failures do
      low_hotness = Article.find_by(title: "Top ten Interview tips")
      high_hotness = Article.find_by(title: "Top ten Ruby tips")
      low_hotness.update_columns(hotness_score: 10)
      high_hotness.update_columns(hotness_score: 100)

      relation = described_class.call({ q: "tips" })
      sql = relation.to_sql

      expect(relation.map(&:id)).to eq([high_hotness.id, low_hotness.id])
      expect(sql).to include("COALESCE(articles.published, false) = TRUE")
      expect(sql).to include("(articles.published_at + INTERVAL '0 seconds') <=")
      expect(sql).to include("(articles.score + 0) >=")
      expect(sql).to include("(articles.hotness_score + 0) DESC")
      expect(sql).not_to include("ts_rank")
      expect(sql).not_to include("INNER JOIN")
    end

    it "orders by score expression and keeps lower published_at bound indexable when both q and top are present",
       :aggregate_failures do
      low_score = Article.find_by(title: "Top ten Interview tips")
      high_score = Article.find_by(title: "Top ten Ruby tips")
      stale_article = Article.find_by(title: "Frontend Frameworks")
      low_score.update_columns(score: 5, hotness_score: 500)
      high_score.update_columns(score: 50, hotness_score: 5)
      stale_article.update!(title: "Top ten Legacy tips")
      stale_article.update_columns(score: 500, published_at: 30.days.ago)

      relation = described_class.call({ q: "tips", top: 7 })
      sql = relation.to_sql

      expect(relation.map(&:id)).to eq([high_score.id, low_score.id])
      expect(sql).to include('"articles"."published" = TRUE')
      expect(sql).to include("(articles.published_at + INTERVAL '0 seconds') <=")
      expect(sql).to include("(published_at >")
      expect(sql).not_to include("(articles.published_at + INTERVAL '0 seconds') >")
      expect(sql).to include("(articles.score + 0) >=")
      expect(sql).to include("(articles.score + 0) DESC")
      expect(sql).not_to include("ts_rank")
    end

    it "falls back to DEFAULT_PER_PAGE when per_page is blank or non-positive" do
      relation = described_class.call({ q: "tips", per_page: "" })
      expect(relation.limit_value).to eq(described_class::DEFAULT_PER_PAGE)
    end
  end

  context "when there is a top parameter" do
    it "shows the most popular articles in the last n days" do
      article = Article.find_by(title: "Frontend Frameworks")
      article.update_column(:published_at, 30.days.ago)

      # The two not included is the one that has publiched set to false.
      articles = described_class.call({ top: 10 })
      expect(articles.count).to eq(3)
    end

    it "clamps top to MAX_TOP_DAYS", :aggregate_failures do
      within_window = Article.find_by(title: "Top ten Ruby tips")
      outside_window = Article.find_by(title: "Top ten Interview tips")
      within_window.update_column(:published_at, 700.days.ago)
      outside_window.update_column(:published_at, 800.days.ago)

      results = described_class.call({ q: "tips", top: 1500 }).to_a

      expect(results).to include(within_window)
      expect(results).not_to include(outside_window)
    end
  end
end
