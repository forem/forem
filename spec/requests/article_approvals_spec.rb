require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "ArticleApprovals" do
  before_all { RequestStore.clear! }

  describe "POST article_approvals" do
    let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:tag, refind: true) { create(:tag, requires_approval: true) }
    let_it_be(:second_tag) { create(:tag, requires_approval: false) }
    let_it_be(:third_tag) { create(:tag, requires_approval: false) }
    let_it_be(:article, refind: true) { create(:published_article, user: author, tag_list: tag.name) }
    let_it_be(:mixed_tags_article, refind: true) do
      create(:published_article, user: author, tag_list: [tag.name, second_tag.name])
    end
    let_it_be(:unapproved_tags_article, refind: true) do
      create(:published_article, user: author, tag_list: [third_tag.name, second_tag.name])
    end

    context "when user is not tag mod" do
      before do
        sign_in user
      end

      it "does not allow update" do
        expect do
          post "/article_approvals", params: { approved: true, id: article.id }
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when user is a tag mod" do
      before do
        user.add_role(:tag_moderator, tag)
        user.add_role(:trusted)
        sign_in user
      end

      it "allows update when the sole tag or any tag requires approval", :aggregate_failures do
        post "/article_approvals", params: { approved: true, id: article.id }
        expect(article.reload.approved).to be(true)

        post "/article_approvals", params: { approved: true, id: mixed_tags_article.id }
        expect(mixed_tags_article.reload.approved).to be(true)
      end

      it "does not allow update when none of the article's tags require approval", :aggregate_failures do
        expect do
          post "/article_approvals", params: { approved: true, id: unapproved_tags_article.id }
        end.to raise_error(Pundit::NotAuthorizedError)
        expect(unapproved_tags_article.reload.approved).to be(false)

        tag.update_column(:requires_approval, false)
        expect do
          post "/article_approvals", params: { approved: true, id: article.id }
        end.to raise_error(Pundit::NotAuthorizedError)
        expect(article.reload.approved).to be(false)
      end
    end

    context "when user is admin" do
      before do
        user.add_role(:admin)
        sign_in user
      end

      it "does allow update" do
        post "/article_approvals", params: { approved: true, id: article.id }
        expect(article.reload.approved).to be(true)
      end
    end
  end
end
