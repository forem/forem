require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::PodcastEpisodes" do
  before_all { RequestStore.clear! }

  let_it_be(:podcast) { create(:podcast) }
  let_it_be(:other_podcast) { create(:podcast) }
  let_it_be(:unpublished_podcast) { create(:podcast, published: false) }
  let(:headers) { { "Accept" => "application/vnd.forem.api-v1+json" } }

  describe "GET /api/podcast_episodes" do
    it "does not return unreachable podcasts", :aggregate_failures do
      create(:podcast_episode, reachable: false, podcast: podcast)

      get api_podcast_episodes_path, headers: headers

      expect(controller).to be_a(Api::V1::PodcastEpisodesController)
      expect(response.media_type).to eq("application/json")
      expect(response.parsed_body.size).to eq(0)
      expect(response.headers["surrogate-key"].split.to_set).to eq(%w[podcast_episodes podcast_episodes_all].to_set)
    end

    it "does not return reachable podcast episodes belonging to unpublished podcasts" do
      pe = create(:podcast_episode, reachable: true, podcast: unpublished_podcast)

      get api_podcast_episodes_path, headers: headers

      expect(response.parsed_body.pluck("id")).not_to include(pe.id)
    end

    it "returns episode and podcast JSON, surrogate keys, and V1 Jbuilder parity", :aggregate_failures do
      podcast_episode = create(:podcast_episode, podcast: podcast)

      get api_podcast_episodes_path, headers: headers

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

      native_body = response.body
      allow(ForemNative).to receive(:serialize_api_podcast_episodes_json).and_return(nil)
      get api_podcast_episodes_path, headers: headers
      expect(response.body).to eq(native_body)
      expect(response.headers["surrogate-key"].split.to_set).to eq(expected_key)
    end

    it "returns episodes in reverse publishing order, supports pagination, and respects API_PER_PAGE_MAX",
       :aggregate_failures do
      pe_mid = create(:podcast_episode, published_at: Time.current, podcast: podcast)
      pe1 = create(:podcast_episode, published_at: 1.day.ago, podcast: podcast)
      pe2 = create(:podcast_episode, published_at: 1.day.from_now, podcast: podcast)

      get api_podcast_episodes_path, headers: headers
      expect(response.parsed_body.pluck("id")).to eq([pe2.id, pe_mid.id, pe1.id])

      get api_podcast_episodes_path, params: { page: 1, per_page: 2 }, headers: headers
      expect(response.parsed_body.length).to eq(2)

      get api_podcast_episodes_path, params: { page: 2, per_page: 2 }, headers: headers
      expect(response.parsed_body.length).to eq(1)

      allow(ApplicationConfig).to receive(:[]).and_return(nil)
      allow(ApplicationConfig).to receive(:[]).with("APP_PROTOCOL").and_return("http://")
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return(2)

      get api_podcast_episodes_path, params: { per_page: 10 }, headers: headers
      expect(response.parsed_body.count).to eq(2)
    end

    context "when given a username parameter" do
      it "returns only podcasts for a given username", :aggregate_failures do
        pe1 = create(:podcast_episode, podcast: podcast)
        create(:podcast_episode, podcast: other_podcast)

        get api_podcast_episodes_path(username: podcast.slug), headers: headers
        expect(response.parsed_body.pluck("id")).to eq([pe1.id])
        expect(response.headers["surrogate-key"].split).to include(
          "podcast_episodes", "podcast_episodes_all", "podcasts/#{podcast.slug}", pe1.record_key
        )
      end

      it "returns not found if the episode belongs to an unpublished podcast" do
        create(:podcast_episode, podcast: unpublished_podcast)

        get api_podcast_episodes_path(username: unpublished_podcast.slug), headers: headers

        expect(response).to have_http_status(:not_found)
      end

      it "returns not found if the podcast episode is unreachable" do
        create(:podcast_episode, reachable: false, podcast: podcast)

        get api_podcast_episodes_path(username: podcast.slug), headers: headers

        expect(response).to have_http_status(:not_found)
      end

      it "returns not found if the username does not exist" do
        get api_podcast_episodes_path(username: "foobar"), headers: headers

        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
