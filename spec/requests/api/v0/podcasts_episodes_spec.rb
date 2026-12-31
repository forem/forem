require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V0::PodcastEpisodes" do
  before_all { RequestStore.clear! }

  let_it_be(:podcast) { create(:podcast) }
  let_it_be(:podcast_episode) { create(:podcast_episode, title: "Ep <1> & Friends 🚀", podcast: podcast) }

  # Shared Api::PodcastEpisodesController matrix lives in spec/requests/api/v1/podcasts_episodes_spec.rb.
  describe "GET /api/podcast_episodes" do
    it "dispatches to V0 and returns expected episode and podcast JSON with surrogate keys", :aggregate_failures do
      get api_podcast_episodes_path

      expect(controller).to be_a(Api::V0::PodcastEpisodesController)
      expect(response.media_type).to eq("application/json")
      response_episode = response.parsed_body.first
      expect(response_episode.keys).to match_array(%w[class_name type_of id path image_url title podcast])

      expect(response_episode["type_of"]).to eq("podcast_episodes")
      expect(response_episode["class_name"]).to eq("PodcastEpisode")
      %w[id path title].each do |attr|
        expect(response_episode[attr]).to eq(podcast_episode.public_send(attr))
      end
      expect(response_episode["image_url"]).to eq(podcast_episode.podcast.image_url)
      expect(response_episode["podcast"]["title"]).to eq(podcast_episode.podcast.title)
      expect(response_episode["podcast"]["slug"]).to eq(podcast_episode.podcast.slug)
      expect(response_episode["podcast"]["image_url"]).to eq(podcast_episode.podcast.image_url)

      expected_key = ["podcast_episodes", "podcast_episodes_all", podcast_episode.record_key].to_set
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
    end

    it "matches Jbuilder byte-for-byte via ForemNative", :aggregate_failures do
      native_results = []
      allow(ForemNative).to receive(:serialize_api_podcast_episodes_json).and_wrap_original do |method, *args, **kwargs|
        method.call(*args, **kwargs).tap { |res| native_results << res }
      end

      get api_podcast_episodes_path
      native_body = response.body
      native_keys = response.headers["surrogate-key"].split.to_set
      expect(native_results.length).to eq(1)
      expect(native_results.first).to be_a(String)

      allow(ForemNative).to receive(:serialize_api_podcast_episodes_json).and_return(nil)
      get api_podcast_episodes_path
      expect(native_body).to eq(response.body)
      expect(response.headers["surrogate-key"].split.to_set).to eq(native_keys)
    end
  end
end
