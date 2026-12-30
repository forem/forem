require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::Tag, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:reactor) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:tag) { "tag" }
  let_it_be(:article) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let_it_be(:tagged_article, refind: true) { create(:article, user: author, tags: tag, with_main_image: false) }
  let_it_be(:unpublished_article) do
    create(:article, user: author, published: false, with_tags: false, with_main_image: false)
  end

  it "returns published articles only", :aggregate_failures do
    result = described_class.call
    expect(result).to include article
    expect(result).not_to include unpublished_article
  end

  context "with tag" do
    it "returns articles with the specified tag", :aggregate_failures do
      result = described_class.call(tag)
      expect(result).to include tagged_article
      expect(result).not_to include(article, unpublished_article)
    end
  end

  it "loads the feed without querying reactions while still returning each article's reaction categories",
     :aggregate_failures do
    create(:reaction, user: reactor, reactable: tagged_article, category: "like")
    reaction_queries = []
    callback = lambda do |_name, _start, _finish, _id, payload|
      reaction_queries << payload[:sql] if payload[:sql].include?('"reactions"')
    end

    stories = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { described_class.call(tag).load }

    expect(reaction_queries).to be_empty
    story = stories.detect { |item| item.id == tagged_article.id }
    expect(story.public_reaction_categories.map(&:slug)).to eq([:like])
  end
end
