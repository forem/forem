require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Favorites::Fetch, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:leader) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_leader) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:commenter) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: other_author, with_tags: false, with_main_image: false) }
  let_it_be(:second_article, refind: true) do
    create(:article, user: other_author, with_tags: false, with_main_image: false)
  end
  let_it_be(:author_article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, user: commenter, commentable: second_article) }
  let_it_be(:author_comment, refind: true) { create(:comment, user: author, commentable: article) }

  def favorite(favoritable, user, favorited_at)
    favoritable.update_columns(favorited_by_user_id: user.id, favorited_at: favorited_at)
    favoritable
  end

  context "when scoped to an author" do
    it "returns the author's articles and comments picked as gems by anyone" do
      favorite(author_article, leader, 1.hour.ago)
      favorite(author_comment, other_leader, 2.hours.ago)

      expect(described_class.call(author: author)).to eq([author_article, author_comment])
    end

    it "excludes gems given to other authors and the author's ungemmed content" do
      favorite(article, leader, 1.hour.ago)

      expect(described_class.call(author: author)).to be_empty
    end
  end

  context "when scoped to a user" do
    it "returns that user's favorited articles and comments" do
      favorite(article, leader, 1.hour.ago)
      favorite(comment, leader, 2.hours.ago)

      expect(described_class.call(user: leader)).to eq([article, comment])
    end

    it "excludes favorites claimed by other users" do
      favorite(article, other_leader, 1.hour.ago)

      expect(described_class.call(user: leader)).to be_empty
    end

    it "excludes unfavorited content" do
      expect(described_class.call(user: leader)).to be_empty
    end

    it "orders by favorited_at, newest first" do
      older = favorite(second_article, leader, 3.days.ago)
      newer = favorite(article, leader, 1.day.ago)

      expect(described_class.call(user: leader)).to eq([newer, older])
    end
  end

  context "without a user" do
    it "returns favorites claimed by any user" do
      favorite(article, leader, 1.hour.ago)
      favorite(comment, other_leader, 2.hours.ago)

      expect(described_class.call).to eq([article, comment])
    end

    it "excludes unfavorited content" do
      expect(described_class.call).to be_empty
    end
  end

  describe "pagination" do
    it "returns only the requested page" do
      newer = favorite(article, leader, 1.day.ago)
      older = favorite(second_article, leader, 2.days.ago)

      expect(described_class.call(user: leader, page: 1, per_page: 1)).to eq([newer])
      expect(described_class.call(user: leader, page: 2, per_page: 1)).to eq([older])
    end

    it "reports the total count across both types" do
      favorite(article, leader, 1.day.ago)
      favorite(comment, leader, 2.days.ago)

      result = described_class.call(user: leader, page: 1, per_page: 1)

      expect(result.total_count).to eq(2)
      expect(result.total_pages).to eq(2)
      expect(result.current_page).to eq(1)
    end

    it "treats a nil page as the first page" do
      favorite(article, leader, 1.day.ago)

      expect(described_class.call(user: leader, page: nil)).to eq([article])
    end
  end
end
