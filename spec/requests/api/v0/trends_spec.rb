require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V0::Trends" do
  before_all { RequestStore.clear! }

  let_it_be(:trend1) { create(:trend, name: "Ruby 3.4", score: 10, first_observed_at: 1.day.ago) }
  let_it_be(:trend2) { create(:trend, name: "AI Agents", score: 20, first_observed_at: 2.days.ago) }
  let_it_be(:author) { create(:user, profile_image: nil) }
  let_it_be(:article1) { create_article("AI agents are taking over", 100) }
  let_it_be(:article2) { create_article("Building my first AI agent", 50) }
  let_it_be(:article3) { create_article("Ruby 3.4 patterns", 10) }

  def create_article(title, score)
    create(:article, user: author, title: title, score: score, with_tags: false, with_main_image: false)
  end

  before_all do
    create(:trend_membership, trend: trend2, article: article1, distance: 0.1)
    create(:trend_membership, trend: trend2, article: article2, distance: 0.2)
    create(:trend_membership, trend: trend1, article: article3, distance: 0.05)
  end

  # Shares Api::TrendsController with V1; pagination and sort permutations run in api/v1/trends_spec.rb.
  describe "V0 trends routing" do
    it "routes index, show, and articles endpoints with JSON payloads, surrogate keys, and 404s",
       :aggregate_failures do
      get "/api/trends"

      expect(controller).to be_a(Api::V0::TrendsController)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.size).to eq(2)
      expect(response.parsed_body.first["name"]).to eq("AI Agents")
      expect(response.parsed_body.last["name"]).to eq("Ruby 3.4")

      trend_json = response.parsed_body.first
      expect(trend_json.keys).to match_array(
        %w[
          type_of id name slug description key_questions score articles_count
          cover_image first_observed_at last_observed_at created_at updated_at
        ],
      )
      expect(trend_json["type_of"]).to eq("trend")
      expect(trend_json["name"]).to eq("AI Agents")
      expect(trend_json["score"]).to eq(20.0)

      expected_keys = ["trends", trend1.record_key, trend2.record_key].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_keys)

      get "/api/trends/#{trend1.id}"

      expect(controller).to be_a(Api::V0::TrendsController)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["name"]).to eq("Ruby 3.4")
      expect(response.headers["surrogate-key"]).to eq(trend1.record_key)

      get "/api/trends/#{trend2.slug}"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["name"]).to eq("AI Agents")
      expect(response.parsed_body).to have_key("top_articles")

      get "/api/trends/does-not-exist"

      expect(response).to have_http_status(:not_found)

      get "/api/trends/#{trend2.slug}/articles"

      expect(controller).to be_a(Api::V0::TrendsController)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.size).to eq(2)
      expect(response.parsed_body.first["title"]).to eq("AI agents are taking over")
      expect(response.parsed_body.last["title"]).to eq("Building my first AI agent")

      expected_keys = [trend2.record_key, article1.record_key, article2.record_key].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_keys)

      get "/api/trends/#{trend2.id}/articles"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.size).to eq(2)

      get "/api/trends/does-not-exist/articles"

      expect(response).to have_http_status(:not_found)
    end
  end
end
