require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::ReadingList" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret, refind: true) { create(:api_secret, user: user) }
  let_it_be(:author_1) do
    create(:user, profile_image: nil).tap { |u| u.profile.update!(website_url: "https://author-0.example.com") }
  end
  let_it_be(:author_2) do
    create(:user, profile_image: nil).tap { |u| u.profile.update!(website_url: "https://author-1.example.com") }
  end
  let_it_be(:author_3) do
    create(:user, profile_image: nil).tap { |u| u.profile.update!(website_url: "https://author-2.example.com") }
  end
  let_it_be(:article_1, refind: true) { create(:article, user: author_1, with_tags: false, with_main_image: false) }
  let_it_be(:article_2, refind: true) { create(:article, user: author_2, with_tags: false, with_main_image: false) }
  let_it_be(:article_3, refind: true) { create(:article, user: author_3, with_tags: false, with_main_image: false) }

  let(:authors) { [author_1, author_2, author_3] }
  let(:articles) { [article_1, article_2, article_3] }

  let(:headers) do
    {
      "api-key" => api_secret.secret,
      "content-type" => "application/json",
      "Accept" => "application/vnd.forem.api-v1+json"
    }
  end

  describe "GET /api/readinglist" do
    context "when unauthenticated" do
      it "returns unauthorized", :aggregate_failures do
        get api_readinglist_index_path, headers: { "Accept" => "application/vnd.forem.api-v1+json" }
        expect(controller).to be_a(Api::V1::ReadinglistController)
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when unauthorized" do
      it "returns unauthorized", :aggregate_failures do
        get api_readinglist_index_path, headers: headers.merge({ "api-key" => "invalid api key" })
        expect(controller).to be_a(Api::V1::ReadinglistController)
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      it "returns proper response specification", :aggregate_failures do
        get api_readinglist_index_path, headers: headers
        expect(controller).to be_a(Api::V1::ReadinglistController)
        expect(response.media_type).to eq("application/json")
        expect(response).to have_http_status(:ok)
      end

      it "doesn't return archived reactions", :aggregate_failures do
        create(:reading_reaction, user: user, reactable: articles.first)
        create(:reading_reaction, user: user, reactable: articles.second, status: :archived)
        get api_readinglist_index_path, headers: headers
        expect(response.parsed_body.length).to eq(1)
        expect(response.parsed_body.first.dig("article", "id")).to eq(articles.first.id)
      end

      it "doesn't return unpublished or scheduled articles and excludes them from pagination slots",
         :aggregate_failures do
        published_article = article_1
        unpublished_article = article_2
        scheduled_article = article_3
        create(:reading_reaction, user: user, reactable: published_article, created_at: 2.minutes.ago)
        create(:reading_reaction, user: user, reactable: unpublished_article, created_at: 1.minute.ago)
        create(:reading_reaction, user: user, reactable: scheduled_article, created_at: Time.current)
        unpublished_article.update_columns(published: false, title: "Draft Title")
        scheduled_article.update_columns(published: true, published_at: 1.day.from_now, title: "Scheduled Title")

        get api_readinglist_index_path, headers: headers, params: { page: 1, per_page: 1 }
        expect(response).to have_http_status(:ok)
        returned_article_ids = response.parsed_body.map { |item| item.dig("article", "id") }
        expect(returned_article_ids).to eq([published_article.id])
      end

      it "supports pagination", :aggregate_failures do
        articles.each_with_index do |article, index|
          create(:reading_reaction, user: user, reactable: article, created_at: (3 - index).minutes.ago)
        end
        get api_readinglist_index_path, headers: headers, params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
        expect(response.parsed_body.first.dig("article", "id")).to eq(article_1.id)
      end

      it "doesn't return reading list items from other users" do
        articles.each { |article| create(:reading_reaction, user: user, reactable: article) }
        articles.first(2).each { |article| create(:reading_reaction, user: user2, reactable: article) }
        get api_readinglist_index_path, headers: headers
        expect(response.parsed_body.length).to eq(3)
      end

      it "hydrates joined author profile website_url without N+1 profile queries", :aggregate_failures do
        articles.each { |article| create(:reading_reaction, user: user, reactable: article) }

        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get api_readinglist_index_path, headers: headers
        end

        expect(response).to have_http_status(:ok)
        expect(queries.grep(/FROM "profiles"/i)).to be_empty
        expect(response.parsed_body.map { |item| item.dig("article", "user", "website_url") })
          .to match_array(authors.map(&:processed_website_url))
      end
    end
  end
end
