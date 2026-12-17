require "rails_helper"

RSpec.describe "Sorting Dashboard Articles" do
  # Dashboard article rows render neither author avatars nor article tags/main images.
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:article_options) { { user: user, with_tags: false, with_main_image: false } }
  let(:article1) do
    create(:article, **article_options, published_at: 10.minutes.ago, created_at: 1.day.ago,
                                        public_reactions_count: 5, page_views_count: 0, comments_count: 100)
  end
  let(:article2) do
    create(:article, **article_options, published_at: 1.minute.ago, created_at: 2.days.ago,
                                        public_reactions_count: 1, page_views_count: 10, comments_count: 0)
  end
  let(:article3) do
    create(:article, **article_options, published_at: 5.minutes.ago, created_at: 3.days.ago,
                                        public_reactions_count: 0, page_views_count: 1000, comments_count: 50)
  end
  let(:articles) { [article1, article2, article3] }

  def articles_on_page(url)
    visit url
    page.all(".spec__dashboard-story .spec__comments-count").map do |element|
      articles.detect { |article| article.comments_count == element.text.to_i }
    end
  end

  before do
    articles
    sign_in user
  end

  it "shows articles in the order requested by each sort option", :aggregate_failures do
    {
      "/dashboard" => [article1, article2, article3], # default: created_at DESC
      "/dashboard?sort=creation-asc" => [article3, article2, article1],
      "/dashboard?sort=comments-desc" => [article1, article3, article2],
      "/dashboard?sort=views-asc" => [article1, article2, article3],
      "/dashboard?sort=reactions-asc" => [article3, article2, article1],
      "/dashboard?sort=published-desc" => [article2, article3, article1]
    }.each do |url, expected_articles|
      expect(articles_on_page(url)).to eq(expected_articles), "unexpected order for #{url}"
    end
  end
end
