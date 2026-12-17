require "rails_helper"

RSpec.describe "ReadingListItems" do
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:separate_user) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user_id: user.id, with_tags: false, with_main_image: false) }
  let(:reaction) { create(:reading_reaction, reactable: article, user_id: user.id) }
  let(:unauthorized_reaction) { create(:reading_reaction, reactable: article, user_id: separate_user.id) }

  before do
    sign_in user
  end

  describe "GET reading list" do
    it "returns reading list page", :aggregate_failures do
      get "/readinglist"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Reading List")
      expect(response.body).to include('id="reading-list"')
      expect(response.body).to include('data-view="valid,confirmed"')
    end

    context "when viewing archived items" do
      it "sets the correct archive view parameter" do
        get "/readinglist/archive"
        expect(response.body).to include('data-view="archived"')
      end
    end
  end

  describe "PUT reading_list_items/:id" do
    it "returns archives item if no param" do
      expect do
        put "/reading_list_items/#{reaction.id}"
      end.to change { user.reload.last_reacted_at }
      expect(reaction.reload.status).to eq("archived")
    end

    it "unarchives an item if current_status is passed as archived" do
      expect do
        put "/reading_list_items/#{reaction.id}", params: { current_status: "archived" }
      end.to change { user.reload.last_reacted_at }
      expect(reaction.reload.status).to eq("valid")
    end

    it "returns not found if current_user is not the reaction user" do
      expect do
        put "/reading_list_items/#{unauthorized_reaction.id}"
      end.to raise_error(ActiveRecord::RecordNotFound)
      expect(unauthorized_reaction.reload.status).to eq("valid")
    end

    it "raises NotAuthorizedError when unauthenticated" do
      sign_out user
      expect { put "/reading_list_items/#{reaction.id}" }.to raise_error(Pundit::NotAuthorizedError)
      expect(reaction.reload.status).to eq("valid")
    end

    it "returns not found for non-readinglist reactions owned by the current user" do
      like_reaction = create(:reaction, reactable: article, user: user, category: "like")

      expect do
        put "/reading_list_items/#{like_reaction.id}"
      end.to raise_error(ActiveRecord::RecordNotFound)
      expect(like_reaction.reload.status).to eq("valid")
    end

    it "does not change the status of an invalidated moderation reaction" do
      trusted_user = create(:user, :trusted, :without_profile, profile_image: nil)
      vomit_reaction = create(:vomit_reaction, reactable: article, user: trusted_user, status: "invalid")
      sign_in trusted_user

      expect do
        put "/reading_list_items/#{vomit_reaction.id}", params: { current_status: "archived" }
      end.to raise_error(ActiveRecord::RecordNotFound)
      expect(vomit_reaction.reload.status).to eq("invalid")
      expect(vomit_reaction.points).to eq(0.0)
    end
  end
end
