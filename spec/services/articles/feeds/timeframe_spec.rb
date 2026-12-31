require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::Timeframe, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:hot_article) do
    create(:article, :past, user: author, with_tags: false, with_main_image: false,
                            hotness_score: 1000, score: 1000, past_published_at: 3.hours.ago)
  end
  let_it_be(:low_scoring_article) do
    create(:article, user: author, with_tags: false, with_main_image: false, score: -1000)
  end
  let_it_be(:moderately_high_scoring_article) do
    create(:article, user: author, with_tags: false, with_main_image: false, score: 20)
  end
  let_it_be(:month_old_article) do
    create(:article, :past, user: author, with_tags: false, with_main_image: false, past_published_at: 1.month.ago)
  end

  it "returns correct articles ordered by score", :aggregate_failures do
    result = described_class.call("week")
    expect(result.slice(0, 2)).to eq [hot_article, moderately_high_scoring_article]
    expect(result).not_to include(low_scoring_article)
    expect(result).not_to include(month_old_article)
  end

  it "returns low scoring articles if lower score is passed" do
    result = described_class.call("week", minimum_score: -1001)
    expect(result).to include(low_scoring_article)
  end

  it "includes articles older than 5 years when timeframe is 'infinity'" do
    ancient_article = create(:article, :past, user: author, with_tags: false, with_main_image: false,
                                              score: 500, past_published_at: 6.years.ago)
    result = described_class.call("infinity")
    expect(result).to include(ancient_article)
  end

  it "breaks ties between equally scored articles by id descending" do
    tied_articles = create_list(:article, 3, user: author, with_tags: false, with_main_image: false, score: 50)
    result_ids = described_class.call("week").ids.select { |id| tied_articles.map(&:id).include?(id) }

    expect(result_ids).to eq(tied_articles.map(&:id).sort.reverse)
  end
end
