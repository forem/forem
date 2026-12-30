require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::Latest, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:reactor) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:hot_article) do
    create(:article, :past, user: author, with_tags: false, with_main_image: false,
                            hotness_score: 1000, score: 1000, past_published_at: 3.hours.ago)
  end
  let_it_be(:newest_article, refind: true) do
    create(:article, :past, user: author, with_tags: false, with_main_image: false, past_published_at: 1.hour.ago)
  end
  let_it_be(:month_old_article) do
    create(:article, :past, user: author, with_tags: false, with_main_image: false, past_published_at: 1.month.ago)
  end
  let_it_be(:low_scoring_article) do
    create(:article, user: author, with_tags: false, with_main_image: false, score: -1000)
  end

  it "returns articles ordered by publishing date descending" do
    result = described_class.call
    expect(result).to eq [newest_article, hot_article, month_old_article]
  end

  it "only returns articles with scores above the minimum" do
    expect(described_class.call).not_to include(low_scoring_article)
  end

  it "loads the feed without querying reactions while still returning each article's reaction categories",
     :aggregate_failures do
    create(:reaction, user: reactor, reactable: newest_article, category: "like")
    reaction_queries = []
    callback = lambda do |_name, _start, _finish, _id, payload|
      reaction_queries << payload[:sql] if payload[:sql].include?('"reactions"')
    end

    stories = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { described_class.call.load }

    expect(reaction_queries).to be_empty
    story = stories.detect { |article| article.id == newest_article.id }
    expect(story.public_reaction_categories.map(&:slug)).to eq([:like])
  end
end
