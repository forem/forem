require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "/admin/advanced/tools/feed_playground" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }

  describe "GET /admin/advanced/tools/feed_playground" do
    context "when the user is not an admin" do
      before { sign_in user }

      it "blocks the request" do
        expect do
          get feed_playground_admin_tools_path
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when the user is a super admin" do
      before do
        sign_in super_admin
        get feed_playground_admin_tools_path
      end

      it "allows the request" do
        expect(response).to have_http_status(:ok)
      end
    end

    context "when the user is a single resource admin" do
      before do
        user.add_role(:single_resource_admin, Tool)
        sign_in user
        get feed_playground_admin_tools_path
      end

      it "allows the request" do
        expect(response).to have_http_status(:ok)
      end
    end

    context "when the user is the wrong single resource admin" do
      before do
        user.add_role(:single_resource_admin, Article)
        sign_in user
      end

      it "blocks the request" do
        expect do
          get feed_playground_admin_tools_path
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "POST /admin/advanced/tools/feed_playground" do
    context "when the user is a super admin" do
      before do
        sign_in super_admin
        post feed_playground_admin_tools_path, params: { config: "sddsdsdsdsds" }
      end

      it "allows the request and shows a JSON parse error", :aggregate_failures do
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("unexpected token at")
      end
    end
  end
end
