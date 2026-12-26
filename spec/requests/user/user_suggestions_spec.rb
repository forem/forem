require "rails_helper"

RSpec.describe "Users" do
  describe "GET /users" do
    let(:user) { create(:user, username: "Sloan") }

    context "when no state params are present" do
      it "returns no users" do
        sign_in user
        get users_path

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to be_empty
      end
    end

    context "when sidebar_suggestions params are present" do
      it "returns no sidebar suggestions for an authenticated user" do
        sign_in create(:user)

        get users_path(state: "sidebar_suggestions")

        expect(response.parsed_body).to be_empty
      end

      it "suggests authors from the requested subforem after switching communities", :aggregate_failures do
        first_subforem = create(:subforem, discoverable: true)
        second_subforem = create(:subforem, discoverable: true)
        first_article = create(:article, tags: "html", subforem: first_subforem, with_main_image: false)
        second_article = create(:article, tags: "html", subforem: second_subforem, with_main_image: false)
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        allow(Subforem).to receive_messages(disabled_by_env?: false, cached_default_id: first_subforem.id)
        allow(Subforem).to receive(:cached_id_by_domain).and_call_original
        allow(Subforem).to receive(:cached_id_by_domain).with(first_subforem.domain).and_return(first_subforem.id)
        allow(Subforem).to receive(:cached_id_by_domain).with(second_subforem.domain).and_return(second_subforem.id)
        sign_in user

        get users_path(state: "sidebar_suggestions", tag: "html", passed_domain: first_subforem.domain)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to contain_exactly(hash_including("id" => first_article.user_id))

        get users_path(state: "sidebar_suggestions", tag: "html", passed_domain: second_subforem.domain)
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to contain_exactly(hash_including("id" => second_article.user_id))
      end
    end
  end
end
