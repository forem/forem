require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

# Shares Api::EventsController with V1 (spec/requests/api/v1/events_spec.rb).
RSpec.describe "Api::V0::Events" do
  before_all { RequestStore.clear! }

  let_it_be(:admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:admin_api_secret) { create(:api_secret, user: admin) }
  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user_api_secret) { create(:api_secret, user: user) }
  let_it_be(:published_event, refind: true) do
    create(:event, published: true, full_details: "Detailed context notes for agent")
  end
  let_it_be(:draft_event) { create(:event, published: false) }

  let(:admin_headers) { { "api-key" => admin_api_secret.secret, "content-type" => "application/json" } }
  let(:user_headers) { { "api-key" => user_api_secret.secret, "content-type" => "application/json" } }

  describe "GET /api/events" do
    it "scopes published and draft visibility by role on V0 with deprecation header", :aggregate_failures do
      get "/api/events"
      expect(response).to have_http_status(:success)
      expect(controller).to be_a(Api::V0::EventsController)
      expect(response.headers["Warning"]).to include("V0 (beta) API")
      expect(response.parsed_body.pluck("id")).to eq([published_event.id])

      get "/api/events", headers: user_headers
      expect(response.parsed_body.pluck("id")).to contain_exactly(published_event.id)

      get "/api/events", headers: admin_headers
      expect(response.parsed_body.pluck("id")).to contain_exactly(published_event.id, draft_event.id)
    end

    context "when filtering by type_of" do
      let_it_be(:challenge_event) { create(:event, published: true, type_of: :challenge) }
      let_it_be(:draft_challenge_event) { create(:event, published: false, type_of: :challenge) }
      let_it_be(:stream_event) { create(:event, published: true, type_of: :live_stream) }
      let_it_be(:meetup_event) { create(:event, published: true, type_of: :meetup) }
      let_it_be(:conference_event) { create(:event, published: true, type_of: :conference) }

      it "filters by type_of for guests, basic users, and admins and ignores invalid values", :aggregate_failures do
        get "/api/events", params: { type_of: "challenge" }
        expect(response).to have_http_status(:success)

        json = response.parsed_body
        expect(json.pluck("id")).to contain_exactly(challenge_event.id)

        get "/api/events", params: { type_of: "meetup" }
        expect(response).to have_http_status(:success)
        expect(response.parsed_body.pluck("id")).to contain_exactly(meetup_event.id)

        get "/api/events", params: { type_of: "conference" }
        expect(response).to have_http_status(:success)
        expect(response.parsed_body.pluck("id")).to contain_exactly(conference_event.id)

        get "/api/events", params: { type_of: "live_stream" }, headers: user_headers
        expect(response).to have_http_status(:success)

        json = response.parsed_body
        expect(json.pluck("id")).to include(stream_event.id)
        expect(json.pluck("id")).not_to include(challenge_event.id)

        get "/api/events", params: { type_of: "challenge" }, headers: admin_headers
        expect(response).to have_http_status(:success)

        json = response.parsed_body
        expect(json.pluck("id")).to contain_exactly(challenge_event.id, draft_challenge_event.id)

        get "/api/events", params: { type_of: "nonexistent_type" }
        expect(response).to have_http_status(:success)

        json = response.parsed_body
        expect(json.pluck("id")).to include(published_event.id, challenge_event.id, stream_event.id)
      end
    end

    context "when events have tags" do
      before do
        create_list(:event, 2, published: true, tag_list: "ruby, webdev")
      end

      it "returns each event's tag_list and loads taggings in one query" do
        taggings_queries = 0
        count_taggings = lambda do |*, payload|
          taggings_queries += 1 if payload[:sql].include?('FROM "taggings"')
        end

        ActiveSupport::Notifications.subscribed(count_taggings, "sql.active_record") do
          get "/api/events"
        end

        json = response.parsed_body
        tagged = json.reject { |event| event["id"] == published_event.id }
        expect(tagged.size).to eq(2)
        expect(tagged.pluck("tag_list")).to all(contain_exactly("ruby", "webdev"))
        expect(taggings_queries).to eq(1)
      end
    end
  end

  describe "GET /api/events/:id" do
    context "when requesting a published event with full_details" do
      it "returns the event including full_details" do
        get "/api/events/#{published_event.id}"
        expect(response).to have_http_status(:success)

        json = response.parsed_body
        expect(json["full_details"]).to eq("Detailed context notes for agent")
      end
    end

    context "when requesting a draft event" do
      it "returns 404 for guests and basic users and 200 for administrators", :aggregate_failures do
        get "/api/events/#{draft_event.id}"
        expect(response).to have_http_status(:not_found)

        get "/api/events/#{draft_event.id}", headers: user_headers
        expect(response).to have_http_status(:not_found)

        get "/api/events/#{draft_event.id}", headers: admin_headers
        expect(response).to have_http_status(:success)
      end
    end
  end

  describe "POST /api/events" do
    let(:valid_params) do
      {
        event: {
          title: "New Stream",
          event_name_slug: "new-stream",
          event_variation_slug: "v1",
          full_details: "Exhaustive event details and speaker roster",
          start_time: 1.day.from_now,
          end_time: 2.days.from_now,
          type_of: "live_stream",
          primary_stream_url: "https://twitch.tv/ThePracticalDev",
          published: false
        }
      }.to_json
    end

    it "blocks non-admins and allows administrators to create events with full_details", :aggregate_failures do
      post "/api/events", params: valid_params, headers: { "content-type" => "application/json" }
      expect(response).to have_http_status(:unauthorized)

      post "/api/events", params: valid_params, headers: user_headers
      expect(response).to have_http_status(:unauthorized)

      expect do
        post "/api/events", params: valid_params, headers: admin_headers
      end.to change(Event, :count).by(1)
      expect(response).to have_http_status(:created)
      expect(Event.last.full_details).to eq("Exhaustive event details and speaker roster")
      expect(response.parsed_body["full_details"]).to eq("Exhaustive event details and speaker roster")
    end
  end

  describe "PATCH /api/events/:id" do
    let(:event) { published_event }
    let(:update_params) do
      {
        event: {
          title: "Updated Stream Title",
          full_details: "Updated comprehensive agenda and FAQ dump"
        }
      }.to_json
    end

    it "blocks non-admins and lets admins update full_details, allow_articles, and priority_elevation",
       :aggregate_failures do
      patch "/api/events/#{event.id}", params: update_params, headers: { "content-type" => "application/json" }
      expect(response).to have_http_status(:unauthorized)

      patch "/api/events/#{event.id}", params: update_params, headers: user_headers
      expect(response).to have_http_status(:unauthorized)

      patch "/api/events/#{event.id}", params: update_params, headers: admin_headers
      expect(response).to have_http_status(:success)
      expect(event.reload.title).to eq("Updated Stream Title")
      expect(event.full_details).to eq("Updated comprehensive agenda and FAQ dump")
      expect(response.parsed_body["full_details"]).to eq("Updated comprehensive agenda and FAQ dump")

      expect(event).to have_attributes(allow_articles: false, priority_elevation: false, elevated: false)

      patch "/api/events/#{event.id}",
            params: { event: { allow_articles: true } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:success)
      expect(event.reload.allow_articles).to be(true)
      expect(response.parsed_body["allow_articles"]).to be(true)

      patch "/api/events/#{event.id}",
            params: { event: { priority_elevation: true } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:success)
      expect(event.reload.priority_elevation).to be(true)
      expect(event.elevated).to be(true)
      expect(response.parsed_body["priority_elevation"]).to be(true)
      expect(response.parsed_body["elevated"]).to be(true)
    end
  end

  describe "multipart banner_image and cover_image uploads" do
    let(:image_file) { fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png") }
    let(:second_image_file) { fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png") }
    let(:invalid_file) { fixture_file_upload(Rails.root.join("spec/fixtures/files/profile_fields.csv"), "text/csv") }
    let(:admin_multipart_headers) { { "api-key" => admin_api_secret.secret } }
    let(:user_multipart_headers) { { "api-key" => user_api_secret.secret } }

    it "allows administrators to upload distinct banner_image and cover_image on POST /api/events" do
      post "/api/events",
           params: {
             event: {
               title: "Multipart Conf",
               event_name_slug: "multipart-conf",
               event_variation_slug: "2026",
               start_time: 1.day.from_now.iso8601,
               end_time: 2.days.from_now.iso8601,
               type_of: "conference",
               published: true,
               banner_image: image_file,
               cover_image: second_image_file
             }
           },
           headers: admin_multipart_headers

      expect(response).to have_http_status(:created)
      created = Event.find(response.parsed_body["id"])
      expect(created.banner_image).to be_present
      expect(created.cover_image).to be_present
      expect(response.parsed_body["banner_image_url"]).to include("banner_image")
      expect(response.parsed_body["social_image_url"]).to include("cover_image")
    end

    it "allows administrators to upload banner_image on PATCH /api/events/:id" do
      patch "/api/events/#{published_event.id}",
            params: { event: { banner_image: image_file } },
            headers: admin_multipart_headers

      expect(response).to have_http_status(:success)
      expect(published_event.reload.banner_image).to be_present
      expect(published_event.cover_image.file).to be_nil
      expect(response.parsed_body["banner_image_url"]).to include("banner_image")
    end

    it "denies non-admin users attempting multipart image upload" do
      patch "/api/events/#{published_event.id}",
            params: { event: { banner_image: image_file } },
            headers: user_multipart_headers

      expect(response).to have_http_status(:unauthorized)
      expect(published_event.reload.banner_image.file).to be_nil
    end

    it "rejects invalid non-image file uploads with unprocessable_entity" do
      patch "/api/events/#{published_event.id}",
            params: { event: { banner_image: invalid_file } },
            headers: admin_multipart_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to be_present
      expect(published_event.reload.banner_image.file).to be_nil
    end
  end
end
