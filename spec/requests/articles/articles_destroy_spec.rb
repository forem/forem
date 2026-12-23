require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "ArticlesDestroy" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

  before do
    sign_in user
  end

  context "when DELETE /articles/:slug" do
    it "destroyed an article" do
      delete "/articles/#{article.id}"
      destroyed_article = Article.find_by(id: article.id)
      expect(destroyed_article).to be_nil
    end

    it "schedules a RemoveAllWorker if there are comments" do
      create(:comment, commentable: article, user: user)
      sidekiq_assert_enqueued_with(job: Notifications::RemoveAllWorker) do
        delete "/articles/#{article.id}"
      end
    end

    it "removes all previous published notifications" do
      create(:notification, notifiable: article, action: "Published", user: user)
      expect do
        delete "/articles/#{article.id}"
      end.to change(Notification, :count).by(-1)
    end

    it "busts the author profile cache" do
      allow(EdgeCache::BustUser).to receive(:call)

      delete "/articles/#{article.id}"

      expect(EdgeCache::BustUser).to have_received(:call).with(user)
    end

    it "doesn't destroy another person's article" do
      article2 = create(:article, user: other_user, with_tags: false, with_main_image: false)
      expect do
        delete "/articles/#{article2.id}"
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "when GET /delete_confirm" do
    context "without an article" do
      it "renders not_found" do
        expect do
          get "#{article.path}_1/delete_confirm"
        end.to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "with an article the current user wrote" do
      it "renders success" do
        get "#{article.path}/delete_confirm"
        expect(response).to be_successful
      end
    end

    context "when an admin attempts to delete an article" do
      before do
        other_user.add_role(:admin)
        sign_in other_user
      end

      it "renders success" do
        get "#{article.path}/delete_confirm"
        expect(response).to be_successful
      end
    end

    context "when another user attempts to delete someone's article" do
      before { sign_in other_user }

      it "raises a policy error" do
        expect do
          get "#{article.path}/delete_confirm"
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end
end
