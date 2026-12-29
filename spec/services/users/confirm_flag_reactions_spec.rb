require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::ConfirmFlagReactions, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:user2, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:article2, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:article3, refind: true) { create(:article, user: user2, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, user: user, commentable: article2) }
  let_it_be(:comment2, refind: true) { create(:comment, user: user, commentable: article) }

  it "doesn't fail when user has no reactions" do
    described_class.call(user)
  end

  context "with flag reactions" do
    let_it_be(:user_flag, refind: true) do
      create(:reaction, category: "vomit", status: "valid", reactable: user, user: user2)
    end
    let_it_be(:article_flag, refind: true) do
      create(:reaction, category: "vomit", status: "valid", reactable: article, user: user2)
    end
    let_it_be(:article2_flag, refind: true) do
      create(:reaction, category: "vomit", status: "valid", reactable: article2, user: user2)
    end
    let_it_be(:comment_flag, refind: true) do
      create(:reaction, category: "vomit", status: "valid", reactable: comment, user: user2)
    end
    let_it_be(:comment2_flag, refind: true) do
      create(:reaction, category: "vomit", status: "valid", reactable: comment2, user: user2)
    end

    it "updates statuses of the flag reactions to user, articles and comments", :aggregate_failures do
      described_class.call(user)
      expect(user_flag.reload.status).to eq("confirmed")
      expect(article_flag.reload.status).to eq("confirmed")
      expect(article2_flag.reload.status).to eq("confirmed")
      expect(comment_flag.reload.status).to eq("confirmed")
      expect(comment2_flag.reload.status).to eq("confirmed")
    end

    it "doesn't update non-flag (non-vomit) reactions", :aggregate_failures do
      reaction = create(:reaction, category: "thumbsup", status: "valid", reactable: user, user: user2)
      reaction2 = create(:reaction, category: "thumbsdown", status: "valid", reactable: article, user: user2)

      described_class.call(user)

      expect(reaction.reload.status).to eq("valid")
      expect(reaction2.reload.status).to eq("valid")
    end

    it "doesn't update other users reports", :aggregate_failures do
      user2_flag = create(:reaction, category: "vomit", status: "valid", reactable: user2, user: user)
      article3_flag = create(:reaction, category: "vomit", status: "valid", reactable: article3, user: user)

      described_class.call(user)

      expect(user2_flag.reload.status).to eq("valid")
      expect(article3_flag.reload.status).to eq("valid")
    end
  end
end
