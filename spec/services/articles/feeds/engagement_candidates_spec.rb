require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::EngagementCandidates, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:minimum_score) { Settings::UserExperience.home_feed_minimum_score }
  let_it_be(:article_attrs) { { user: other_author, published: true, with_tags: false, with_main_image: false } }
  # Seed non-monotonic primary-key order relative to score DESC.
  let_it_be(:lower) { create(:article, **article_attrs, score: minimum_score + 1) }
  let_it_be(:higher) { create(:article, **article_attrs, score: minimum_score + 100) }
  let_it_be(:eligible) { create(:article, **article_attrs, score: minimum_score + 10) }
  let_it_be(:low) { create(:article, **article_attrs, score: minimum_score - 1) }
  let_it_be(:busy) do
    create(:article, **article_attrs, score: minimum_score + 10).tap { |a| a.update_column(:comments_count, 6) }
  end
  let_it_be(:draft) { create(:article, **article_attrs, published: false, score: minimum_score + 10) }
  let_it_be(:own) { create(:article, **article_attrs, user: user, score: minimum_score + 10) }

  subject(:feed) { described_class.call(exclude_author: user) }

  it "includes high-quality, under-discussed published posts" do
    expect(feed).to include(eligible)
  end

  it "excludes posts below the minimum score" do
    expect(feed).not_to include(low)
  end

  it "excludes posts with more than 5 comments" do
    expect(feed).not_to include(busy)
  end

  it "excludes unpublished posts" do
    expect(feed).not_to include(draft)
  end

  it "excludes the posts of the user given as exclude_author" do
    expect(feed).not_to include(own)
  end

  it "orders by score, highest first" do
    expect(feed.to_a).to eq([higher, eligible, lower])
  end
end
