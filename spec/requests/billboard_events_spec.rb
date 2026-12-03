# spec/requests/billboard_events_spec.rb
require "rails_helper"

RSpec.describe "BillboardEvents", type: :request do
  let(:user) { create(:user) }
  let(:article) { create(:article) }
  let(:billboard) { create(:billboard, name: "test") }

  before do
    # Stub out session_current_user_id and geolocation
    allow_any_instance_of(BillboardEventsController)
      .to receive(:session_current_user_id).and_return(user.id)
    allow_any_instance_of(BillboardEventsController)
      .to receive(:client_geolocation).and_return("test-geo")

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
        article_id: article.id
      }
    end
  
    it "creates a BillboardEvent, enqueues the worker, and returns the ID as JSON" do
      expect {
        post billboard_events_path, params: { billboard_event: base_params }
      }.to change(BillboardEvent, :count).by(1)
        .and change(Billboards::DataUpdateWorker.jobs, :size).by(1)

      event = BillboardEvent.last
      expect(event.context_type).to eq("home")
      expect(event.category).to eq("impression")
      expect(event.billboard_id).to eq(billboard.id)
      expect(event.article_id).to eq(article.id)
      expect(event.user_id).to eq(user.id)

      expect(response.status).to eq(200)
      expect(request.session_options[:skip]).to be(true)
      json = JSON.parse(response.body)
      expect(json["id"]).to eq(event.id)
    end

    [nil, :json].each do |format|
      it "records a partner impression from a crawler via #{format || 'form data'} without tabulating it",
         :aggregate_failures do
        crawler_ua = "Mozilla/5.0 (compatible; GoogleOther)"
        event_params = base_params.merge(category: "partner_impression", user_agent: crawler_ua)

        expect do
          post bb_tabulations_path, params: { billboard_event: event_params }, as: format
        end.not_to change(Billboards::DataUpdateWorker.jobs, :size)

        expect(response).to have_http_status(:ok)
        event = BillboardEvent.find(response.parsed_body.fetch("id"))
        expect(event).to have_attributes(category: "partner_impression", user_agent: crawler_ua,
                                         geolocation: "test-geo", billboard_id: billboard.id, article_id: article.id,
                                         context_type: "home", user_id: user.id, seconds_visible: 0)
      end
    end

    it "checks the billboard exists inline without a separate SELECT query" do
      billboard
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("display_ads") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        post bb_tabulations_path, params: { billboard_event: base_params }
      end

      expect(BillboardEvent.last.billboard_id).to eq(billboard.id)
      expect(queries.grep(/\ASELECT/)).to be_empty
      expect(queries).to contain_exactly(
        a_string_including('WHERE EXISTS (SELECT 1 FROM "display_ads" WHERE "display_ads"."id" ='),
      )
    end

    it "inserts the event in a single statement that keeps synchronous_commit off" do
      billboard
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?(BillboardEvent.table_name) }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        post bb_tabulations_path, params: { billboard_event: base_params }
      end

      expect(queries.size).to eq(1)
      expect(queries.first).to start_with("SET LOCAL synchronous_commit TO OFF; INSERT")
      event = BillboardEvent.last
      expect(response.parsed_body).to eq("id" => event.id)
      expect(event).to have_attributes(billboard_id: billboard.id, user_id: user.id, geolocation: "test-geo",
                                       counts_for: 1, seconds_visible: 10)
      expect(event.created_at).to be_within(1.minute).of(Time.current)
      expect(event.updated_at).to eq(event.created_at)
    end

    it "does not create an event for a billboard that does not exist" do
      missing_id_params = { billboard_event: base_params.merge(billboard_id: billboard.id + 1000) }
      expect { post bb_tabulations_path, params: missing_id_params }.not_to change(BillboardEvent, :count)
      expect(response).to have_http_status(:ok)
    end

    it "does not create an event when billboard_id is not a single id" do
      array_id_params = { billboard_event: base_params.merge(billboard_id: [billboard.id]) }
      expect { post bb_tabulations_path, params: array_id_params }.not_to change(BillboardEvent, :count)
    end

    context "when recording user_agent" do
      let(:header_ua) { "Mozilla/5.0 (X11; Linux x86_64) Gecko/20100101 Firefox/128.0" }
      let(:param_ua) { "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15" }

      it "records user_agent from the User-Agent request header when not in params" do
        post bb_tabulations_path,
             params: { billboard_event: base_params },
             headers: { "User-Agent" => header_ua }

        expect(BillboardEvent.last.user_agent).to eq(header_ua)
      end

      it "records user_agent from billboard_event params when provided by client JS" do
        post bb_tabulations_path,
             params: { billboard_event: base_params.merge(user_agent: param_ua) },
             headers: { "User-Agent" => header_ua }

        expect(BillboardEvent.last.user_agent).to eq(param_ua)
      end

      it "records user_agent from top-level params when provided" do
        post bb_tabulations_path,
             params: { billboard_event: base_params, user_agent: param_ua },
             headers: { "User-Agent" => header_ua }

        expect(BillboardEvent.last.user_agent).to eq(param_ua)
      end

      it "falls back to the User-Agent request header when param user_agent is blank" do
        post bb_tabulations_path,
             params: { billboard_event: base_params.merge(user_agent: "") },
             headers: { "User-Agent" => header_ua }

        expect(BillboardEvent.last.user_agent).to eq(header_ua)
      end

      it "records user_agent for legacy display_ad_event params" do
        post display_ad_events_path,
             params: { display_ad_event: base_params.except(:billboard_id).merge(display_ad_id: billboard.id) },
             headers: { "User-Agent" => header_ua }

        expect(BillboardEvent.last).to have_attributes(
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

      it "records an anonymous embed event with its user_agent" do
        embed_ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/126.0.0.0"
        post bb_tabulations_path,
             params: { billboard_event: base_params },
             headers: { "Origin" => embed_origin, "User-Agent" => embed_ua }

        event = BillboardEvent.last
        expect(event.context_type).to eq(BillboardEvent::CONTEXT_TYPE_EMBED)
        expect(event.user_id).to be_nil
        expect(event.user_agent).to eq(embed_ua)
      end

      it "allows the cross-origin preflight" do
        options bb_tabulations_path, headers: {
          "Origin" => embed_origin,
          "Access-Control-Request-Method" => "POST",
          "Access-Control-Request-Headers" => "content-type"
        }

        expect(response.headers["Access-Control-Allow-Origin"]).to eq(embed_origin)
      end

      it "does not allow other origins" do
        options bb_tabulations_path, headers: {
          "Origin" => "https://example.com",
          "Access-Control-Request-Method" => "POST"
        }

        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
      end

      it "keeps the session user for other origins" do
        post bb_tabulations_path, params: { billboard_event: base_params }, headers: { "Origin" => "https://example.com" }

        expect(BillboardEvent.last).to have_attributes(user_id: user.id, context_type: "home")
      end
    end
  end

  describe "PATCH /bb_tabulations/:id" do
    context "when event exists and is an impression" do
      let!(:event) { create(:billboard_event, billboard: billboard, category: "impression", user: user, seconds_visible: 10) }

      it "updates seconds_visible by 10 without a preliminary find_by query if not updated recently" do
        event.update_column(:updated_at, 10.seconds.ago)
        allow(BillboardEvent).to receive(:find_by).and_call_original
        patch "/bb_tabulations/#{event.id}"
        expect([response.status, event.reload.seconds_visible]).to eq([200, 20])
        expect(request.session_options[:skip]).to be(true)
        expect(BillboardEvent).not_to have_received(:find_by)
      end

      it "updates with a single SQL statement that keeps synchronous_commit off" do
        event.update_column(:updated_at, 10.seconds.ago)
        # Request-wide middleware (e.g. subforem lookups) also queries, so only count the event table.
        queries = []
        callback = lambda do |*, payload|
          queries << payload[:sql] if payload[:sql].include?(BillboardEvent.table_name)
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          patch "/bb_tabulations/#{event.id}"
        end

        expect(response).to have_http_status(:ok)
        expect(queries.size).to eq(1)
        expect(queries.first).to start_with("SET LOCAL synchronous_commit TO OFF; UPDATE")
        expect(event.reload.seconds_visible).to eq(20)
      end

      it "returns too_many_requests if updated too recently" do
        patch "/bb_tabulations/#{event.id}"
        expect(response.status).to eq(429)
        expect(event.reload.seconds_visible).to eq(10)
      end
    end

    context "when event category is not impression" do
      let!(:event) { create(:billboard_event, billboard: billboard, category: "click", user: user, seconds_visible: 10) }

      it "does not update seconds_visible" do
        event.update_column(:updated_at, 10.seconds.ago)
        patch "/bb_tabulations/#{event.id}"
        expect(response.status).to eq(200)
        expect(event.reload.seconds_visible).to eq(10)
      end
    end

    it "does not add visible time to a partner impression" do
      event = create(:billboard_event, billboard: billboard, category: "partner_impression", user: user,
                                       seconds_visible: 0, updated_at: 10.seconds.ago)

      expect { patch "/bb_tabulations/#{event.id}" }.not_to(change { event.reload.seconds_visible })
      expect(response).to have_http_status(:ok)
    end

    context "when event is for another user" do
      let(:other_user) { create(:user) }
      let!(:event) { create(:billboard_event, billboard: billboard, category: "impression", user: other_user, seconds_visible: 10) }

      it "returns forbidden status" do
        event.update_column(:updated_at, 10.seconds.ago)
        patch "/bb_tabulations/#{event.id}"
        expect(response.status).to eq(403)
        expect(event.reload.seconds_visible).to eq(10)
      end
    end

    context "when event does not exist" do
      it "returns not found status" do
        patch "/bb_tabulations/999999"
        expect(response.status).to eq(404)
      end

      it "returns not found status for a non-numeric id" do
        patch "/bb_tabulations/not-an-id"
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "Middlewares::MetalTelemetryFastPath" do
    let!(:article) { create(:article) }

    it "handles JSON POST /bb_tabulations in the fast path without invoking BillboardEvent.create_with_async_commit" do
      allow(BillboardEvent).to receive(:create_with_async_commit).and_call_original

      post "/bb_tabulations",
           params: {
             billboard_event: {
               billboard_id: billboard.id,
               category: "impression",
               context_type: "article",
               article_id: article.id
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
        article_id: article.id,
        user_id: user.id,
        user_agent: "FastPathAgent/1.0",
      )
    end

    it "preserves query-string article_id when JSON body omits article_id" do
      post "/bb_tabulations?article_id=#{article.id}",
           params: {
             billboard_event: {
               billboard_id: billboard.id,
               category: "impression",
               context_type: "article"
             }
           }.to_json,
           headers: { "CONTENT_TYPE" => "application/json" }

      expect(response).to have_http_status(:ok)
      event = BillboardEvent.find(response.parsed_body["id"])
      expect(event.article_id).to eq(article.id)
    end

    it "raises InvalidAuthenticityToken and skips session commit on mismatched Origin when forgery protection runs" do
      allow(Rails.env).to receive(:test?).and_return(false)
      middleware = Middlewares::MetalTelemetryFastPath.new(->(_env) { [200, {}, ["deferred"]] })
      allow(middleware).to receive(:forgery_protection_enabled?).and_return(true)
      session_opts = {}
      env = Rack::MockRequest.env_for(
        "http://forem.test/bb_tabulations",
        method: "POST",
        "HTTP_ORIGIN" => "https://evil.example.com",
        Rack::RACK_SESSION_OPTIONS => session_opts,
      )

      expect { middleware.call(env) }.to raise_error(ActionController::InvalidAuthenticityToken)
      expect(session_opts[:skip]).to be(true)
    end

    it "reconnects and retries once when exec_query raises ActiveRecord::ConnectionFailed in the fast path" do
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
  end
end
