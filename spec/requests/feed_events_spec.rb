require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "FeedEvents" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let(:payload_event) do
    {
      article_id: 1,
      article_position: 4,
      category: :click,
      context_type: FeedEvent::CONTEXT_TYPE_HOME
    }
  end
  let(:event_params) { payload_event.merge(article_id: article.id) }

  around do |example|
    previous_store = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rack::Attack.cache.store = previous_store
  end

  describe "POST /feed_events" do
    context "when user is signed in" do
      before do
        sign_in user
      end

      it "creates click, impression, and idempotent client-ID events without ActiveRecord instantiation",
         :aggregate_failures do
        allow(FeedEvent).to receive(:new).and_call_original
        expect { post "/feed_events", params: { feed_events: [event_params] } }.to change(FeedEvent, :count).by(1)

        expect(response).to be_successful
        expect(request.session_options[:skip]).to be(true)
        expect(FeedEvent).not_to have_received(:new)
        expect(article.feed_events.first).to have_attributes(
          user_id: user.id,
          article_position: 4,
          category: "click",
          context_type: "home",
        )

        impression_params = event_params.merge(category: :impression)
        expect { post "/feed_events", params: { feed_events: [impression_params] } }.to change(FeedEvent, :count).by(1)
        expect(response).to be_successful
        expect(article.feed_events.order(:id).last.category).to eq("impression")

        Timecop.travel(6.minutes.from_now) do
          event = event_params.merge(event_id: SecureRandom.uuid)
          expect { post "/feed_events", params: { feed_events: [event] } }.to change(FeedEvent, :count).by(1)
          expect(response).to be_successful
          expect(article.feed_events.order(:id).last.event_id).to eq(event[:event_id])

          Timecop.travel(6.minutes.from_now) do
            expect { post "/feed_events", params: { feed_events: [event] } }.not_to change(FeedEvent, :count)
          end
          expect(response).to be_successful
        end
      end

      it "filters malformed event IDs and missing categories and rejects lone malformed UUIDs",
         :aggregate_failures do
        expect do
          post "/feed_events", params: { feed_events: [event_params.merge(event_id: "invalid")] }
        end.not_to change(FeedEvent, :count)
        expect(response).to be_successful

        events = [event_params.merge(event_id: "invalid"), event_params.except(:category), event_params]
        expect { post "/feed_events", params: { feed_events: events } }.to change(FeedEvent, :count).by(1)
        expect(response).to be_successful
      end

      it "rejects oversized or malformed batches and respects the kill switch", :aggregate_failures do
        events = Array.new(21) { payload_event.merge(event_id: SecureRandom.uuid) }
        expect { post "/feed_events", params: { feed_events: events } }.not_to change(FeedEventReceipt, :count)
        expect(response).to have_http_status(:payload_too_large)

        post "/feed_events", params: { feed_events: ["invalid"] }
        expect(response).to have_http_status(:bad_request)

        allow(FeatureFlag).to receive(:enabled?).with(:disable_browser_feed_events).and_return(true)
        expect { post "/feed_events", params: { feed_events: [event_params] } }.not_to change(FeedEvent, :count)
        expect(response).to be_successful
      end

      it "bounds per-user admission and supplies Retry-After", :aggregate_failures do
        expect(FeedEventsController::REQUESTS_PER_MINUTE).to eq(120)
        stub_const("FeedEventsController::REQUESTS_PER_MINUTE", 2)

        Timecop.freeze do
          allow(FeedEvents::BulkUpsert).to receive(:call)
          2.times { post "/feed_events", params: { feed_events: [payload_event] } }
          post "/feed_events", params: { feed_events: [payload_event] }
          expect(response).to have_http_status(:too_many_requests)
          expect(response.headers["Retry-After"]).to eq("60")
          expect(FeedEvents::BulkUpsert).to have_received(:call).exactly(2).times
          Timecop.travel(61.seconds.from_now) do
            post "/feed_events", params: { feed_events: [payload_event] }
            expect(response).to be_successful
            expect(FeedEvents::BulkUpsert).to have_received(:call).exactly(3).times
          end
        end
      end

      it "creates multiple events in a batch" do
        second_article = create(:article, user: user, with_tags: false, with_main_image: false)
        events = [
          {
            article_id: article.id,
            article_position: 20,
            category: :impression,
            context_type: FeedEvent::CONTEXT_TYPE_HOME
          },
          {
            article_id: article.id,
            article_position: 20,
            category: :click,
            context_type: FeedEvent::CONTEXT_TYPE_HOME
          },
          {
            article_id: second_article.id,
            article_position: 7,
            category: :impression,
            context_type: FeedEvent::CONTEXT_TYPE_TAG
          },
          {
            article_id: second_article.id,
            article_position: 7,
            category: :click,
            context_type: FeedEvent::CONTEXT_TYPE_TAG
          },
        ]
        expect { post "/feed_events", params: { feed_events: events } }.to change(FeedEvent, :count).by(4)
        expect(response).to be_successful
      end
    end

    context "when user is not signed in" do
      it "silently does not create an event" do
        expect { post "/feed_events", params: { feed_events: [event_params] } }.not_to change(FeedEvent, :count)
        expect(response).to be_successful
      end
    end

    context "when a token is provided" do
      let(:token)          { JWT.encode({ "user_id" => user.id }, Rails.application.secret_key_base, "HS256") }
      let(:headers)        { { "Authorization" => "Bearer #{token}" } }

      it "creates feed events when passed as Authorization header or jwt param", :aggregate_failures do
        expect do
          post "/feed_events", params: { feed_events: [event_params] }, headers: headers
        end.to change(FeedEvent, :count).by(1)

        expect(response).to be_successful
        expect(article.feed_events.first).to have_attributes(
          user_id: user.id,
          article_id: article.id,
          article_position: 4,
          category: "click",
          context_type: "home",
        )

        impression_params = event_params.merge(category: :impression)
        expect do
          post "/feed_events", params: { feed_events: [impression_params], jwt: token }
        end.to change(FeedEvent, :count).by(1)

        expect(response).to be_successful
        expect(article.feed_events.order(:id).last).to have_attributes(
          user_id: user.id,
          article_id: article.id,
          article_position: 4,
          category: "impression",
          context_type: "home",
        )
      end
    end
  end
end
