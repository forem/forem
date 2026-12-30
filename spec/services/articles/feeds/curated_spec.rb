require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Articles::Feeds::Curated do
  before_all { RequestStore.clear! }

  let_it_be(:leader) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:fav_attrs) { { user: author, favorited_by_user: leader, with_main_image: false } }
  # Seed non-monotonic primary-key order relative to favorited_at DESC.
  let_it_be(:oldest_favorited) { create(:article, **fav_attrs, favorited_at: 2.hours.ago, with_tags: false) }
  let_it_be(:recently_favorited) { create(:article, **fav_attrs, favorited_at: 10.minutes.ago, tags: "ruby") }
  let_it_be(:mid_favorited) { create(:article, **fav_attrs, favorited_at: 1.hour.ago, tags: "javascript") }
  let_it_be(:unfavorited_article) { create(:article, user: author, with_tags: false, with_main_image: false) }

  let(:user) { build_stubbed(:user, :without_profile, profile_image: nil) }

  describe ".call" do
    it "returns only favorited articles", :aggregate_failures do
      results = described_class.call

      expect(results).to include(recently_favorited, mid_favorited, oldest_favorited)
      expect(results).not_to include(unfavorited_article)
    end

    it "orders articles by favorited_at descending" do
      results = described_class.call

      expect(results.to_a).to eq([recently_favorited, mid_favorited, oldest_favorited])
    end

    it "filters out antifollowed tags for the given user", :aggregate_failures do
      allow(user).to receive(:cached_antifollowed_tag_names).and_return(["ruby"])

      results = described_class.call(user: user)

      expect(results).to include(mid_favorited)
      expect(results).not_to include(recently_favorited)
    end

    it "paginates results" do
      results = described_class.call(number_of_articles: 2, page: 1)

      expect(results.count).to eq(2)
    end
  end
end
