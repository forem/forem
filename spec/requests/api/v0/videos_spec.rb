require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# Shares Api::VideosController with V1; filtering, ordering, pagination,
# and API_PER_PAGE_MAX checks live in spec/requests/api/v1/videos_spec.rb.
RSpec.describe "Api::V0::Videos" do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil, created_at: 1.month.ago) }
  let_it_be(:video_article) do
    create(:article, :video, user: user, title: "Video <1> & Demo 🚀",
                             with_tags: false, with_main_image: false).tap do |article|
      article.update_columns(video_duration_in_seconds: 125.9)
    end
  end

  describe "GET /api/videos" do
    it "returns video json representation and surrogate key", :aggregate_failures do
      get api_videos_path

      expect(controller).to be_a(Api::V0::VideosController)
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

    it "matches Jbuilder byte-for-byte via ForemNative with Float durations", :aggregate_failures do
      native_results = []
      allow(ForemNative).to receive(:serialize_api_videos_json).and_wrap_original do |method, *args|
        method.call(*args).tap { |res| native_results << res }
      end

      get api_videos_path
      native_body = response.body
      expect(native_results.length).to eq(1)
      expect(native_results.first).to be_a(String)
      expect(response.parsed_body.first["video_duration_in_minutes"]).to eq("02:05")

      allow(ForemNative).to receive(:serialize_api_videos_json).and_return(nil)
      get api_videos_path
      expect(native_body).to eq(response.body)
    end
  end
end
