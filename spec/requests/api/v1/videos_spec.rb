require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::Videos" do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil, created_at: 1.month.ago) }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

  def create_article(article_params = {})
    article = create(:article, :video, user: user, title: "video-#{SecureRandom.hex(8)}",
                                       with_tags: false, with_main_image: false)
    article.update_columns(article_params) if article_params.any?
    article
  end

  describe "GET /api/videos" do
    it "treats regular expression characters in the tag param as plain text" do
      create_article(cached_tag_list: "javascript")

      get api_videos_path(tag: "("), headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq([])
    end

    it "returns only eligible video articles with the correct json representation and surrogate key",
       :aggregate_failures do
      video_article = create_article
      create_article(published: false)
      create_article(video: "")
      create(:article, user: user, with_tags: false, with_main_image: false)
      create_article(score: -4)

      expect(Article.with_video.to_sql).to include("articles.video > ''")
      expect(Article.with_video.to_sql).not_to include("IS NULL")

      get api_videos_path, headers: headers

      expect(controller).to be_a(Api::V1::VideosController)
      expect(response.parsed_body.size).to eq(1)

      response_video = response.parsed_body.first
      expected_keys = %w[
        type_of id path cloudinary_video_url title user_id video video_duration_in_minutes video_source_url user
      ]
      expect(response_video.keys).to match_array(expected_keys)

      %w[id path cloudinary_video_url title user_id video video_duration_in_minutes video_source_url].each do |attr|
        expect(response_video[attr]).to eq(video_article.public_send(attr))
      end

      expect(response_video["user"]["name"]).to eq(video_article.user.name)

      expected_key = ["videos", "articles", video_article.record_key].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
    end

    it "orders video articles by descending hotness score, paginates, and respects API_PER_PAGE_MAX",
       :aggregate_failures do
      low = create_article(hotness_score: 5)
      mid = create_article(hotness_score: 9)
      high = create_article(hotness_score: 10)

      get api_videos_path, headers: headers
      expect(response.parsed_body.pluck("id")).to eq([high.id, mid.id, low.id])

      get api_videos_path, params: { page: 1, per_page: 2 }, headers: headers
      expect(response.parsed_body.pluck("id")).to eq([high.id, mid.id])

      get api_videos_path, params: { page: 2, per_page: 2 }, headers: headers
      expect(response.parsed_body.pluck("id")).to eq([low.id])

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)

      get api_videos_path, params: { per_page: 10 }, headers: headers
      expect(response.parsed_body.count).to eq(2)
    end
  end
end
