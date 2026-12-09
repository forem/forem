require "rails_helper"

RSpec.describe "Api::V0::ReadingList" do
  let(:api_secret) { create(:api_secret, user: user) }
  let(:headers) { { "api-key" => api_secret.secret } }

  describe "GET /api/readinglist" do
    let(:readinglist) { create_list(:reading_reaction, 3, user: user) }

    context "when request is unauthenticated" do
      it "return unauthorized" do
        get api_readinglist_index_path
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      let(:user) { create(:user) }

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

      it "matches Jbuilder byte-for-byte via ForemNative under UTC", :aggregate_failures do
        author = create(:user, name: "Ada <Author> & Co.")
        author.profile.update!(website_url: "https://ada.example.com")
        org = create(:organization, name: "Forem & <Friends>")
        article = create(:article, user: author, organization: org, title: "Post <1> & Demo 🚀")
        create(:reading_reaction, user: user, reactable: article)

        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          native_results = []
          allow(ForemNative).to receive(:serialize_api_readinglist_json).and_wrap_original do |method, *args|
            method.call(*args).tap { |res| native_results << res }
          end

          get api_readinglist_index_path, headers: headers
          native_body = response.body
          expect(native_results.length).to eq(1)
          expect(native_results.first).to be_a(String)

          allow(ForemNative).to receive(:serialize_api_readinglist_json).and_return(nil)
          get api_readinglist_index_path, headers: headers
          expect(native_body).to eq(response.body)
        end
      end

      it "excludes unpublished, scheduled, and concurrently unpublished articles via ForemNative under UTC",
         :aggregate_failures do
        published_article = create(:article)
        unpublished_article = create(:article)
        scheduled_article = create(:article)
        create(:reading_reaction, user: user, reactable: published_article, created_at: 2.minutes.ago)
        create(:reading_reaction, user: user, reactable: unpublished_article, created_at: 1.minute.ago)
        create(:reading_reaction, user: user, reactable: scheduled_article, created_at: Time.current)
        unpublished_article.update_columns(published: false, title: "Draft Title")
        scheduled_article.update_columns(published: true, published_at: 1.day.from_now, title: "Scheduled Title")

        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          native_results = []
          allow(ForemNative).to receive(:serialize_api_readinglist_json).and_wrap_original do |method, *args|
            method.call(*args).tap { |res| native_results << res }
          end

          get api_readinglist_index_path, headers: headers, params: { page: 1, per_page: 1 }
          expect(response).to have_http_status(:ok)
          expect(native_results.length).to eq(1)
          expect(response.parsed_body.map { |item| item.dig("article", "id") }).to eq([published_article.id])

          # Simulate an article becoming unpublished between the reactions query and the Article.published lookup
          allow(Article).to receive(:published).and_wrap_original do |original, *args|
            relation = original.call(*args)
            if caller.any? { |line| line.include?("serialize_readinglist_natively") }
              published_article.update_columns(published: false)
            end
            relation
          end

          get api_readinglist_index_path, headers: headers, params: { page: 1, per_page: 1 }
          expect(response).to have_http_status(:ok)
          expect(published_article.reload.published).to be(false)
          expect(response.parsed_body).to eq([])
        end
      end
    end
  end
end
