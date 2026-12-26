require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# Shares Api::ReadinglistController with V1; archived/unpublished/scheduled filtering,
# pagination, user scoping, and profile N+1 checks are covered in
# spec/requests/api/v1/readinglist_spec.rb.
RSpec.describe "Api::V0::ReadingList" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:api_secret, refind: true) { create(:api_secret, user: user) }
  let_it_be(:author) do
    create(:user, name: "Ada <Author> & Co.").tap do |u|
      u.profile.update!(website_url: "https://ada.example.com")
    end
  end
  let_it_be(:organization) { create(:organization, name: "Forem & <Friends>") }
  let_it_be(:native_article, refind: true) do
    create(:article, user: author, organization: organization, title: "Post <1> & Demo 🚀")
  end
  let_it_be(:unpublished_article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end
  let_it_be(:scheduled_article, refind: true) do
    create(:article, user: author, with_tags: false, with_main_image: false)
  end

  let(:headers) { { "api-key" => api_secret.secret } }

  describe "GET /api/readinglist" do
    context "when request is unauthenticated" do
      it "return unauthorized", :aggregate_failures do
        get api_readinglist_index_path
        expect(controller).to be_a(Api::V0::ReadinglistController)
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when request is authenticated" do
      it "returns proper response specification", :aggregate_failures do
        get api_readinglist_index_path, headers: headers
        expect(controller).to be_a(Api::V0::ReadinglistController)
        expect(response.media_type).to eq("application/json")
        expect(response).to have_http_status(:ok)
      end

      it "matches Jbuilder byte-for-byte via ForemNative under UTC", :aggregate_failures do
        create(:reading_reaction, user: user, reactable: native_article)

        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("TZ").and_return("Etc/UTC")

        Time.use_zone("UTC") do
          native_results = []
          allow(ForemNative).to receive(:serialize_api_readinglist_json).and_wrap_original do |method, *args|
            method.call(*args).tap { |res| native_results << res }
          end

          get api_readinglist_index_path, headers: headers
          expect(controller).to be_a(Api::V0::ReadinglistController)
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
        published_article = native_article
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
