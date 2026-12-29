require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/reactions" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:support_admin, refind: true) { create(:user, :support_admin, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, commentable: article, user: user) }
  let_it_be(:article_reaction, refind: true) { create(:reaction, category: "vomit", user: user, reactable: article) }
  let_it_be(:comment_reaction, refind: true) { create(:reaction, category: "vomit", user: user, reactable: comment) }

  describe "PUT /admin/reactions as admin" do
    before do
      sign_in admin
    end

    let(:reaction) { article_reaction }

    it "updates reaction to be confirmed and returns HTTP 200 with success JSON", :aggregate_failures do
      put admin_reaction_path(reaction.id), params: { id: reaction.id, status: "confirmed" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("outcome" => "Success")
      expect(reaction.reload.status).to eq("confirmed")
    end

    it "updates reaction to be invalid" do
      initial_updated_at = reaction.reactable.updated_at

      put admin_reaction_path(reaction.id), params: { id: reaction.id, status: "invalid" }

      expect(reaction.reload.reactable.updated_at).not_to eq(initial_updated_at)
      expect(reaction.reload.status).to eq("invalid")
    end

    it "does not set a non-valid status and returns HTTP 422 with an error", :aggregate_failures do
      put admin_reaction_path(reaction.id), params: { id: reaction.id, status: "confirmedsssss" }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to include("error")
      expect(reaction.reload.status).not_to eq("confirmedsssss")
    end
  end

  describe "PUT /admin/reactions as support admin" do
    before do
      sign_in support_admin
    end

    context "when the reaction is on a comment" do
      let(:reaction) { comment_reaction }

      it "invalidates the flag so the comment's score can recover" do
        put admin_reaction_path(reaction.id), params: { id: reaction.id, status: "invalid" }

        expect(response).to have_http_status(:ok)
        expect(reaction.reload.status).to eq("invalid")
      end

      # Confirmed comment vomits feed the repeat-offender check that can suspend
      # the comment's author, so support admins must not be able to set them.
      it "does not allow confirming the flag" do
        expect do
          put admin_reaction_path(reaction.id), params: { id: reaction.id, status: "confirmed" }
        end.to raise_error(Pundit::NotAuthorizedError)

        expect(reaction.reload.status).not_to eq("confirmed")
      end
    end

    context "when the reaction is not on a comment" do
      let(:reaction) { article_reaction }

      it "does not allow the update" do
        expect do
          put admin_reaction_path(reaction.id), params: { id: reaction.id, status: "invalid" }
        end.to raise_error(Pundit::NotAuthorizedError)

        expect(reaction.reload.status).not_to eq("invalid")
      end
    end
  end

  describe "PUT /admin/reactions as non-admin" do
    before do
      sign_in user
    end

    let(:reaction) { article_reaction }

    it "updates reaction to be confirmed" do
      invalid_request = lambda do
        put admin_reaction_path(reaction.id), params: { id: reaction.id, status: "confirmed" }
      end

      expect { invalid_request.call }.to raise_error(Pundit::NotAuthorizedError)
    end
  end
end
