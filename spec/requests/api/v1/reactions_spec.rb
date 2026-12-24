require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::Reactions" do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, :admin, profile_image: nil)
  end
  let_it_be(:api_secret) { create(:api_secret, user: user) }
  let_it_be(:article, refind: true) do
    create(:article, user: user, with_tags: false, with_main_image: false)
  end
  let(:v1_headers) { { "content-type" => "application/json", "Accept" => "application/vnd.forem.api-v1+json" } }
  let(:auth_header) { v1_headers.merge({ "api-key" => api_secret.secret }) }
  let(:params) do
    {
      reactable_type: "Article",
      reactable_id: "123",
      category: "like"
    }
  end

  context "when unauthenticated and post to toggle" do
    it "returns unauthorized" do
      post api_reactions_toggle_path, params: params.to_json, headers: v1_headers
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when unauthorized and post to toggle" do
    it "returns unauthorized" do
      post api_reactions_toggle_path, params: params.to_json,
                                      headers: v1_headers.merge({ "api-key" => "invalid api key" })
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when authorized and post to toggle" do
    before do
      allow(Rails.cache).to receive(:delete)
      allow(ReactionHandler).to receive(:toggle).and_return(result)
    end

    context "when toggled successfully" do
      let(:result) { ReactionHandler::Result.new reaction: Reaction.new }

      it "responds with success and expected JSON", :aggregate_failures do
        post api_reactions_toggle_path, params: params.to_json, headers: auth_header
        expect(response).to have_http_status(:success)
        expect(response.parsed_body.keys).to contain_exactly("id", "result", "category", "reactable_type",
                                                             "reactable_id")
      end
    end

    context "when toggled unsuccessfully" do
      let(:result) do
        ReactionHandler::Result.new.tap do |bad_result|
          allow(bad_result).to receive_messages(success?: false, errors_as_sentence: "Stuff was bad")
        end
      end

      it "responds with success" do
        post api_reactions_toggle_path, params: params.to_json, headers: auth_header
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end
  end

  context "when unauthenticated and post to create" do
    it "returns unauthorized" do
      post api_reactions_path, params: params.to_json, headers: v1_headers
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when unauthorized and post to create" do
    it "returns unauthorized" do
      post api_reactions_path, params: params.to_json,
                               headers: v1_headers.merge({ "api-key" => "invalid api key" })
      expect(response).to have_http_status(:unauthorized)
    end
  end

  context "when authorized and post to create" do
    before do
      allow(Rails.cache).to receive(:delete)
      allow(ReactionHandler).to receive(:create).and_return(result)
    end

    context "when created successfully" do
      let(:result) { ReactionHandler::Result.new reaction: Reaction.new }

      it "responds with success and expected JSON", :aggregate_failures do
        post api_reactions_path, params: params.to_json, headers: auth_header
        expect(response).to have_http_status(:success)
        expect(response.parsed_body.keys).to contain_exactly("id", "result", "category", "reactable_type",
                                                             "reactable_id")
      end
    end

    context "when created unsuccessfully" do
      let(:result) do
        ReactionHandler::Result.new.tap do |bad_result|
          allow(bad_result).to receive_messages(success?: false, errors_as_sentence: "Stuff was bad")
        end
      end

      it "responds with success" do
        post api_reactions_path, params: params.to_json, headers: auth_header
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end
  end

  describe "unknown category" do
    let(:bad_params) { { reactable_type: "Article", reactable_id: article.id.to_s, category: "not_a_category" } }

    it "responds with unprocessable entity when creating" do
      post api_reactions_path, params: bad_params.to_json, headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "responds with unprocessable entity when toggling" do
      post api_reactions_toggle_path, params: bad_params.to_json, headers: auth_header
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "cache invalidation" do
    let(:params) do
      {
        reactable_type: "Article",
        reactable_id: article.id.to_s,
        category: "like"
      }
    end

    before do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    end

    it "invalidates reaction_counts_for_reactable cache when creating a reaction" do
      cache_key = "reaction_counts_for_reactable-Article-#{article.id}"
      create(:reaction, reactable: article, category: "like", user: user)
      article.public_reaction_categories

      expect do
        post api_reactions_path, params: params.to_json, headers: auth_header
      end.to change { Rails.cache.exist?(cache_key) }.from(true).to(false)
      expect(response).to be_successful
    end

    it "invalidates reaction_counts_for_reactable cache when toggling a reaction" do
      cache_key = "reaction_counts_for_reactable-Article-#{article.id}"
      create(:reaction, reactable: article, category: "like", user: user)
      article.public_reaction_categories

      expect do
        post api_reactions_toggle_path, params: params.to_json, headers: auth_header
      end.to change { Rails.cache.exist?(cache_key) }.from(true).to(false)
      expect(response).to be_successful
    end

    it "calls remove_reaction_counts_cache_key method" do
      controller = Api::V1::ReactionsController.new
      allow(controller).to receive(:remove_reaction_counts_cache_key).and_call_original
      allow(Api::V1::ReactionsController).to receive(:new).and_return(controller)

      post api_reactions_path, params: params.to_json, headers: auth_header

      expect(controller).to have_received(:remove_reaction_counts_cache_key)
    end
  end
end
