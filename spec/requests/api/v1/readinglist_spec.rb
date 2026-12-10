require "rails_helper"

RSpec.describe "Api::V1::ReadingList" do
  let(:user) { create(:user) }
  let(:user2) { create(:user) }
  let(:api_secret) { create(:api_secret, user: user) }
  let(:headers) do
    {
      "api-key" => api_secret.secret,
      "content-type" => "application/json",
      "Accept" => "application/vnd.forem.api-v1+json"
    }
  end

  describe "GET /api/readinglist" do
    let(:readinglist) { create_list(:reading_reaction, 3, user: user) }

    context "when unauthenticated" do
      it "returns unauthorized" do
        get api_readinglist_index_path, headers: { "Accept" => "application/vnd.forem.api-v1+json" }
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when unauthorized" do
      it "returns unauthorized" do
        get api_readinglist_index_path, headers: headers.merge({ "api-key" => "invalid api key" })
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      it "returns proper response specification" do
        get api_readinglist_index_path, headers: headers
        expect(response.media_type).to eq("application/json")
        expect(response).to have_http_status(:ok)
      end

      it "doesn't return archived reactions" do
        create(:reading_reaction, user: user)
        create(:reading_reaction, user: user, status: :archived)
        get api_readinglist_index_path, headers: headers
        expect(response.parsed_body.length).to eq(1)
      end

      it "doesn't return unpublished or scheduled articles and excludes them from pagination slots" do
        published_article = create(:article)
        unpublished_article = create(:article)
        scheduled_article = create(:article)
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

      it "supports pagination" do
        create_list(:reading_reaction, 3, user: user)
        get api_readinglist_index_path, headers: headers, params: { page: 2, per_page: 2 }
        expect(response.parsed_body.length).to eq(1)
      end

      it "doesn't return reading list items from other users" do
        create_list(:reading_reaction, 3, user: user)
        create_list(:reading_reaction, 2, user: user2)
        get api_readinglist_index_path, headers: headers
        expect(response.parsed_body.length).to eq(3)
      end

      it "hydrates joined author profile website_url without N+1 profile queries" do
        authors = Array.new(3) do |i|
          author = create(:user)
          author.profile.update!(website_url: "https://author-#{i}.example.com")
          article = create(:article, user: author)
          create(:reading_reaction, user: user, reactable: article)
          author
        end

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
