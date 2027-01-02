# spec/requests/billboard_events_spec.rb
require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "BillboardEvents" do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:billboard) { create(:billboard, name: "test", organization: nil) }
  let(:article_id) { 42 }

  before do
    # Stub out session_current_user_id and geolocation lazily so pure middleware specs avoid DB setup
    # rubocop:disable RSpec/AnyInstance
    allow_any_instance_of(BillboardEventsController)
      .to receive(:session_current_user_id) { user.id }
    allow_any_instance_of(BillboardEventsController)
      .to receive(:client_geolocation).and_return("test-geo")
    # rubocop:enable RSpec/AnyInstance

    # Ensure Sidekiq is in fake mode and clear any existing jobs
    Sidekiq::Testing.fake!
    Billboards::DataUpdateWorker.clear
  end

  describe "POST /billboard_events" do
    let(:base_params) do
      {
        context_type: "home",
        category: "impression",
        billboard_id: billboard.id,
        article_id: article_id
      }
    end

    it "creates a BillboardEvent in a single async-commit statement with inline existence check, " \
       "enqueues the worker, and returns the ID as JSON", :aggregate_failures do
      user
      billboard
      display_ad_queries = []
      event_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        sql = payload[:sql]
        display_ad_queries << sql if sql.include?("display_ads")
        event_queries << sql if sql.include?(BillboardEvent.table_name)
      end

      expect do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          post billboard_events_path, params: { billboard_event: base_params }
        end
      end.to change(BillboardEvent, :count).by(1)
        .and change(Billboards::DataUpdateWorker.jobs, :size).by(1)

      event = BillboardEvent.last
      expect(response).to have_http_status(:ok)
      expect(request.session_options[:skip]).to be(true)
      expect(response.parsed_body).to eq("id" => event.id)
      expect(event).to have_attributes(
        context_type: "home",
        category: "impression",
        billboard_id: billboard.id,
        article_id: article_id,
        user_id: user.id,
        geolocation: "test-geo",
        counts_for: 1,
        seconds_visible: 10,
      )
      expect(event.created_at).to be_within(1.minute).of(Time.current)
      expect(event.updated_at).to eq(event.created_at)

      expect(display_ad_queries.grep(/\ASELECT/)).to be_empty
      expect(display_ad_queries).to contain_exactly(
        a_string_including('WHERE EXISTS (SELECT 1 FROM "display_ads" WHERE "display_ads"."id" ='),
      )
      expect(event_queries.size).to eq(1)
      expect(event_queries.first).to start_with("SET LOCAL synchronous_commit TO OFF; INSERT")
    end

    it "does not create an event when billboard_id is missing or not a single id", :aggregate_failures do
      missing_id_params = { billboard_event: base_params.merge(billboard_id: billboard.id + 1000) }
      expect { post bb_tabulations_path, params: missing_id_params }.not_to change(BillboardEvent, :count)
      expect(response).to have_http_status(:ok)

      array_id_params = { billboard_event: base_params.merge(billboard_id: [billboard.id]) }
      expect { post bb_tabulations_path, params: array_id_params }.not_to change(BillboardEvent, :count)
    end

    context "when recording user_agent" do
      let(:header_ua) { "Mozilla/5.0 (X11; Linux x86_64) Gecko/20100101 Firefox/128.0" }
      let(:param_ua) { "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15" }

      it "resolves user_agent from params, header fallback, and legacy display_ad_event params",
         :aggregate_failures do
        # Each request must insert its own event; look it up by the returned ID rather than
        # BillboardEvent.last so a silently skipped insert cannot match an earlier event.
        post_event = lambda do |path, params|
          expect { post path, params: params, headers: { "User-Agent" => header_ua } }
            .to change(BillboardEvent, :count).by(1)
          BillboardEvent.find(response.parsed_body["id"])
        end

        expect(post_event.call(bb_tabulations_path, { billboard_event: base_params }).user_agent)
          .to eq(header_ua)
        expect(post_event.call(bb_tabulations_path, { billboard_event: base_params.merge(user_agent: param_ua) })
          .user_agent).to eq(param_ua)
        expect(post_event.call(bb_tabulations_path, { billboard_event: base_params, user_agent: param_ua })
          .user_agent).to eq(param_ua)
        expect(post_event.call(bb_tabulations_path, { billboard_event: base_params.merge(user_agent: "") })
          .user_agent).to eq(header_ua)

        legacy_params = { display_ad_event: base_params.except(:billboard_id).merge(display_ad_id: billboard.id) }
        expect(post_event.call(display_ad_events_path, legacy_params)).to have_attributes(
          billboard_id: billboard.id,
          user_agent: header_ua,
        )
      end
    end

    context "when the request comes from an embedding site" do
      let(:embed_origin) { "https://embed.example.com" }

      before do
        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("BILLBOARD_EMBED_ORIGINS")
          .and_return("#{embed_origin}, https://other-embed.example.com")
      end

      it "records anonymous embed events, enforces CORS preflight, and keeps session user for other origins",
         :aggregate_failures do
        embed_ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/126.0.0.0"
        post bb_tabulations_path,
             params: { billboard_event: base_params },
             headers: { "Origin" => embed_origin, "User-Agent" => embed_ua }

        event = BillboardEvent.last
        expect(event.context_type).to eq(BillboardEvent::CONTEXT_TYPE_EMBED)
        expect(event.user_id).to be_nil
        expect(event.user_agent).to eq(embed_ua)

        options bb_tabulations_path, headers: {
          "Origin" => embed_origin,
          "Access-Control-Request-Method" => "POST",
          "Access-Control-Request-Headers" => "content-type"
        }
        expect(response.headers["Access-Control-Allow-Origin"]).to eq(embed_origin)

        options bb_tabulations_path, headers: {
          "Origin" => "https://example.com",
          "Access-Control-Request-Method" => "POST"
        }
        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil

        post bb_tabulations_path, params: { billboard_event: base_params }, headers: { "Origin" => "https://example.com" }
        expect(BillboardEvent.last).to have_attributes(user_id: user.id, context_type: "home")
      end
    end
  end

  describe "PATCH /bb_tabulations/:id" do
    # Full SQL-level edge cases for BillboardEvent.add_impression_seconds are covered in
    # spec/models/billboard_event_spec.rb.
    it "updates seconds_visible in a single async-commit statement without find_by, then throttles retries",
       :aggregate_failures do
      event = create(:billboard_event, billboard: billboard, category: "impression", user: user, seconds_visible: 10)
      event.update_column(:updated_at, 10.seconds.ago)
      allow(BillboardEvent).to receive(:find_by).and_call_original

      # Request-wide middleware (e.g. subforem lookups) also queries, so only count the event table.
      queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql] if payload[:sql].include?(BillboardEvent.table_name)
      end
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        patch "/bb_tabulations/#{event.id}"
      end

      expect(response).to have_http_status(:ok)
      expect(event.reload.seconds_visible).to eq(20)
      expect(request.session_options[:skip]).to be(true)
      expect(BillboardEvent).not_to have_received(:find_by)
      expect(queries.size).to eq(1)
      expect(queries.first).to start_with("SET LOCAL synchronous_commit TO OFF; UPDATE")

      patch "/bb_tabulations/#{event.id}"
      expect(response).to have_http_status(:too_many_requests)
      expect(event.reload.seconds_visible).to eq(20)
    end

    it "returns 200 for non-impressions, 403 for another user's impression, and 404 for missing or non-numeric ids",
       :aggregate_failures do
      click_event = create(:billboard_event, billboard: billboard, category: "click", user: user, seconds_visible: 10)
      click_event.update_column(:updated_at, 10.seconds.ago)
      patch "/bb_tabulations/#{click_event.id}"
      expect(response).to have_http_status(:ok)
      expect(click_event.reload.seconds_visible).to eq(10)

      other_event = create(:billboard_event, billboard: billboard, category: "impression",
                                             user: other_user, seconds_visible: 10)
      other_event.update_column(:updated_at, 10.seconds.ago)
      patch "/bb_tabulations/#{other_event.id}"
      expect(response).to have_http_status(:forbidden)
      expect(other_event.reload.seconds_visible).to eq(10)

      patch "/bb_tabulations/999999"
      expect(response).to have_http_status(:not_found)

      patch "/bb_tabulations/not-an-id"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "Middlewares::MetalTelemetryFastPath" do
    it "handles JSON POST /bb_tabulations in the fast path and preserves query-string article_id fallback",
       :aggregate_failures do
      allow(BillboardEvent).to receive(:create_with_async_commit).and_call_original

      post "/bb_tabulations",
           params: {
             billboard_event: {
               billboard_id: billboard.id,
               category: "impression",
               context_type: "article",
               article_id: article_id
             }
           }.to_json,
           headers: { "CONTENT_TYPE" => "application/json", "User-Agent" => "FastPathAgent/1.0" }

      expect(response).to have_http_status(:ok)
      created_id = response.parsed_body["id"]
      expect(created_id).to be_present
      expect(BillboardEvent).not_to have_received(:create_with_async_commit)

      event = BillboardEvent.find(created_id)
      expect(event).to have_attributes(
        billboard_id: billboard.id,
        category: "impression",
        context_type: "article",
        article_id: article_id,
        user_id: user.id,
        user_agent: "FastPathAgent/1.0",
      )

      post "/bb_tabulations?article_id=#{article_id}",
           params: {
             billboard_event: {
               billboard_id: billboard.id,
               category: "impression",
               context_type: "article"
             }
           }.to_json,
           headers: { "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:ok)
      fallback_event = BillboardEvent.find(response.parsed_body["id"])
      expect(fallback_event.article_id).to eq(article_id)
    end

    it "raises InvalidAuthenticityToken and skips session commit on mismatched Origin when forgery protection runs",
       :aggregate_failures do
      allow(Rails.env).to receive(:test?).and_return(false)
      middleware = Middlewares::MetalTelemetryFastPath.new(->(_env) { [200, {}, ["deferred"]] })
      allow(middleware).to receive(:forgery_protection_enabled?).and_return(true)
      session_opts = {}
      env = Rack::MockRequest.env_for(
        "http://forem.test/bb_tabulations",
        :method => "POST",
        "HTTP_ORIGIN" => "https://evil.example.com",
        Rack::RACK_SESSION_OPTIONS => session_opts,
      )

      expect { middleware.call(env) }.to raise_error(ActionController::InvalidAuthenticityToken)
      expect(session_opts[:skip]).to be(true)
    end

    it "reconnects and retries once when exec_query raises ActiveRecord::ConnectionFailed in the fast path",
       :aggregate_failures do
      calls = 0
      allow(BillboardEvent.connection).to receive(:reconnect!)
      allow(BillboardEvent.connection).to receive(:exec_query).and_wrap_original do |original, *args|
        calls += 1
        raise ActiveRecord::ConnectionFailed, "PG::ConnectionBad" if calls == 1

        original.call(*args)
      end

      post "/bb_tabulations",
           params: {
             billboard_event: {
               billboard_id: billboard.id,
               category: "impression",
               context_type: "article"
             }
           }.to_json,
           headers: { "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["id"]).to be_present
      expect(BillboardEvent.connection).to have_received(:reconnect!).once
      expect(calls).to eq(2)
    end

    it "strips null bytes from JSON user_agent instead of raising ArgumentError", :aggregate_failures do
      payload = {
        billboard_event: {
          billboard_id: billboard.id,
          category: "impression",
          context_type: "article",
          article_id: article_id,
          user_agent: "Mozilla/5.0 (Windows NT 10.0; rv:78.0) Gecko/20100101 Firefox/78.0\u0000\u0000"
        }
      }.to_json

      expect do
        post "/bb_tabulations",
             params: payload,
             headers: { "CONTENT_TYPE" => "application/json", "User-Agent" => "FallbackAgent/1.0" }
      end.to change(BillboardEvent, :count).by(1)

      expect(response).to have_http_status(:ok)
      event = BillboardEvent.find(response.parsed_body["id"])
      expect(event.user_agent).to eq("Mozilla/5.0 (Windows NT 10.0; rv:78.0) Gecko/20100101 Firefox/78.0")
    end
  end
end
