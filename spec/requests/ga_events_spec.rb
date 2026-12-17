require "rails_helper"

RSpec.describe "GaEvents" do
  describe "POST /fallback_activity_recorder" do
    it "posts to fallback_activity_recorder" do
      post "/fallback_activity_recorder", params: {
        path: "/ben", user_language: "en"
      }.to_json
      expect(response.body).to eq("")
    end

    it "renders normal response even if the Forem instance is private" do
      allow(Settings::UserExperience).to receive(:public).and_return(false)
      post "/fallback_activity_recorder", params: {
        path: "/ben", user_language: "en"
      }.to_json
      expect(response.body).to eq("")
    end

    context "when GA4 is configured" do
      let(:tracking_service) { instance_double(Ga::TrackingService, track_event: nil) }

      before do
        allow(Settings::General).to receive_messages(ga_analytics_4_id: "G-TEST", ga_api_secret: "secret")
        allow(Ga::TrackingService).to receive(:new).and_return(tracking_service)
      end

      it "rejects a truncated JSON body without enqueuing a page_view", :aggregate_failures do
        sidekiq_assert_no_enqueued_jobs(only: Ga::TrackEventWorker) do
          post "/fallback_activity_recorder", params: '{"path":"/example","document_path":"/example'
        end

        expect(response).to have_http_status(:bad_request)
        expect(response.body).to eq("")
        expect(response.cookies["client_id"]).to be_nil
      end

      it "rejects malformed JSON with JSON headers without enqueuing a page_view", :aggregate_failures do
        sidekiq_assert_no_enqueued_jobs(only: Ga::TrackEventWorker) do
          post "/fallback_activity_recorder",
               params: '{"path":"/example","document_path":"/example',
               headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
        end

        expect(response).to have_http_status(:bad_request)
        expect(response.body).to eq("")
        expect(response.cookies["client_id"]).to be_nil
      end

      it "rejects an empty body without enqueuing a page_view", :aggregate_failures do
        sidekiq_assert_no_enqueued_jobs(only: Ga::TrackEventWorker) do
          post "/fallback_activity_recorder", params: ""
        end

        expect(response).to have_http_status(:bad_request)
        expect(response.body).to eq("")
        expect(response.cookies["client_id"]).to be_nil
      end

      it "sends the page_view from a job and sets GA4 numeric client_id and ga_session_id cookies",
         :aggregate_failures do
        sidekiq_assert_enqueued_jobs(1, only: Ga::TrackEventWorker) do
          post "/fallback_activity_recorder", params: { path: "/example", user_language: "en" }.to_json
        end

        expect(response.body).to eq("")
        expect(response.cookies["client_id"]).to match(/\A\d+\.\d+\z/)
        expect(response.cookies["ga_session_id"]).to match(/\A\d+\z/)
        expect(Ga::TrackingService).not_to have_received(:new)
      end

      it "migrates a legacy non-numeric client_id cookie to GA4 format", :aggregate_failures do
        cookies[:client_id] = "vHn78B1VRfEXk.98d5c928-ad27-4fd9-aa0d-7d427cab80d7"

        post "/fallback_activity_recorder", params: { path: "/example", user_language: "en" }.to_json

        expect(response).to have_http_status(:ok)
        expect(response.cookies["client_id"]).to match(/\A\d+\.\d+\z/)
      end

      it "sends a GA4 MP compliant page_view payload with Fastly user_location and no null values",
         :aggregate_failures do
        sidekiq_perform_enqueued_jobs do
          post "/fallback_activity_recorder",
               params: {
                 document_title: "Example",
                 document_path: "/example",
                 path: "/example",
                 user_language: "en-US",
                 referrer: "https://example.com/",
                 user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
                 screen_resolution: "1440x900"
               }.to_json,
               headers: { "X-Client-Geo" => "US-CA" }
        end

        expect(Ga::TrackingService).to have_received(:new).with(
          "G-TEST",
          "secret",
          /\A\d+\.\d+\z/,
          user_id: nil,
          user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
          user_location: { "country_id" => "US", "region_id" => "US-CA" },
        )
        expect(tracking_service).to have_received(:track_event).with(
          "page_view",
          {
            "session_id" => /\A\d+\z/,
            "engagement_time_msec" => 100,
            "page_title" => "Example",
            "page_location" => "#{URL.url}/example",
            "page_referrer" => "https://example.com/",
            "language" => "en-US",
            "screen_resolution" => "1440x900"
          },
        )
      end

      it "extracts signed-in user_id as top-level string and skips session commit without loading User",
         :aggregate_failures do
        user = create(:user)
        sign_in user
        allow(User).to receive(:find_by).and_call_original

        sidekiq_perform_enqueued_jobs do
          post "/fallback_activity_recorder", params: {
            document_title: "Feed",
            document_path: URL.url("/"),
            path: "/",
            user_language: "en",
            referrer: URL.url("/internal")
          }.to_json
        end

        expect(response).to have_http_status(:ok)
        expect(request.session_options[:skip]).to be(true)
        expect(User).not_to have_received(:find_by)
        expect(Ga::TrackingService).to have_received(:new).with(
          "G-TEST",
          "secret",
          /\A\d+\.\d+\z/,
          user_id: user.id.to_s,
          user_agent: nil,
          user_location: nil,
        )
        expect(tracking_service).to have_received(:track_event).with(
          "page_view",
          {
            "session_id" => /\A\d+\z/,
            "engagement_time_msec" => 100,
            "page_title" => "Feed",
            "page_location" => URL.url("/"),
            "language" => "en"
          },
        )
      end

      it "drops bot user agents without setting cookies or enqueuing a job", :aggregate_failures do
        sidekiq_assert_no_enqueued_jobs(only: Ga::TrackEventWorker) do
          post "/fallback_activity_recorder",
               params: { document_title: "Example", path: "/example" }.to_json,
               headers: { "HTTP_USER_AGENT" => "Mozilla/5.0 (compatible; Googlebot/2.1)" }
        end

        expect(response).to have_http_status(:ok)
        expect(response.cookies["client_id"]).to be_nil
        expect(response.cookies["ga_session_id"]).to be_nil
      end

      it "treats a non-string referrer as omitted instead of raising in MetalTelemetryFastPath",
         :aggregate_failures do
        sidekiq_perform_enqueued_jobs do
          post "/fallback_activity_recorder", params: {
            document_title: "Example", path: "/example", user_language: "en", referrer: { url: "https://example.com/" }
          }.to_json
        end

        expect(response).to have_http_status(:ok)
        expect(tracking_service).to have_received(:track_event).with(
          "page_view",
          {
            "session_id" => /\A\d+\z/,
            "engagement_time_msec" => 100,
            "page_title" => "Example",
            "page_location" => "#{URL.url}/example",
            "language" => "en"
          },
        )
      end

      it "treats a non-string referrer as omitted when deferred to GaEventsController", :aggregate_failures do
        allow(ForemNative).to receive(:match_metal_telemetry_route).and_return([:unknown, nil])

        sidekiq_perform_enqueued_jobs do
          post "/fallback_activity_recorder", params: {
            document_title: "Example", path: "/example", user_language: "en", referrer: { url: "https://example.com/" }
          }.to_json
        end

        expect(response).to have_http_status(:ok)
        expect(tracking_service).to have_received(:track_event).with(
          "page_view",
          {
            "session_id" => /\A\d+\z/,
            "engagement_time_msec" => 100,
            "page_title" => "Example",
            "page_location" => "#{URL.url}/example",
            "language" => "en"
          },
        )
      end
    end
  end
end
