require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe RatingVote do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, :trusted, profile_image: nil)
  end
  let_it_be(:user2, refind: true) { create(:user, :without_profile, :trusted, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

  describe "validations" do
    describe "builtin validations" do
      subject { rating_vote }

      let_it_be(:rating_vote, refind: true) { create(:rating_vote, user: user2, article: article) }

      it { is_expected.to belong_to(:article) }
      it { is_expected.to belong_to(:user).optional }

      it { is_expected.to validate_inclusion_of(:context).in_array(%w[explicit readinglist_reaction comment]) }
      it { is_expected.to validate_inclusion_of(:group).in_array(%w[experience_level]) }
      it { is_expected.to validate_numericality_of(:rating).is_greater_than(0.0).is_less_than_or_equal_to(10.0) }
      it { is_expected.to validate_uniqueness_of(:user_id).scoped_to(%i[article_id context]) }
    end
  end

  describe "uniqueness" do
    it "does allow a user to create one rating for one article" do
      rating = build(:rating_vote, article_id: article.id, user_id: user.id)
      expect(rating).to be_valid
    end

    it "does not allow a user to create multiple ratings for one article" do
      create(:rating_vote, article_id: article.id, user_id: user.id)
      rating = build(:rating_vote, article_id: article.id, user_id: user.id)
      expect(rating).not_to be_valid
    end

    it "does allows more than one reaction if different contexts" do
      create(:rating_vote, article_id: article.id, user_id: user.id)
      rating = build(:rating_vote, article_id: article.id, user_id: user.id, context: "readinglist_reaction")
      expect(rating).to be_valid
    end

    it "does allows more than one two reactions if all different contexts" do
      create(:rating_vote, article_id: article.id, user_id: user.id)
      create(:rating_vote, article_id: article.id, user_id: user.id, context: "readinglist_reaction")
      rating = build(:rating_vote, article_id: article.id, user_id: user.id, context: "comment")
      expect(rating).to be_valid
    end
  end

  describe "modifies article rating score" do
    before do
      allow(RatingVotes::AssignRatingWorker).to receive(:perform_async)
    end

    it "assigns article rating" do
      create(:rating_vote, article_id: article.id, user_id: user2.id, rating: 3.0)

      expect(RatingVotes::AssignRatingWorker).to have_received(:perform_async).with(article.id)
    end
  end

  describe "permissions" do
    let_it_be(:untrusted_user) { create(:user, :without_profile, profile_image: nil) }

    it "allows untrusted user to leave readinglist_reaction context rating" do
      rating = build(:rating_vote, article_id: article.id, user_id: untrusted_user.id, context: "readinglist_reaction")
      expect(rating).to be_valid
    end

    it "allows trusted users to make explicit rating" do
      rating = build(:rating_vote, article_id: article.id, user_id: user.id)
      expect(rating).to be_valid
    end

    it "does not allow non-trusted users to make rating" do
      rating = build(:rating_vote, article_id: article.id, user_id: untrusted_user.id)
      expect(rating).not_to be_valid
    end

    it "does allows author to make rating on own post" do
      article = create(:article, user: untrusted_user, with_tags: false, with_main_image: false)
      rating = build(:rating_vote, article_id: article.id, user_id: untrusted_user.id)
      expect(rating).to be_valid
    end
  end

  describe "counter_culture on destroy" do
    it "decrements article and user counts when destroyed directly" do
      vote = create(:rating_vote, article: article, user: user2, rating: 5.0)

      expect { vote.destroy! }
        .to change { article.reload.rating_votes_count }.by(-1)
        .and change { user2.reload.rating_votes_count }.by(-1)
    end

    it "skips updating the article counter when destroyed via article association" do
      create(:rating_vote, article: article, user: user2, rating: 5.0)

      expect { article.destroy! }.to change { user2.reload.rating_votes_count }.by(-1)
    end
  end
end
