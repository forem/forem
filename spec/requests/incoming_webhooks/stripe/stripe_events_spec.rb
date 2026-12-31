require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "IncomingWebhooks::StripeEventsController" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:billboard) { create(:billboard) }
  let_it_be(:last_billboard_event, refind: true) do
    create(
      :billboard_event,
      user: user,
      category: "click",
      created_at: 30.minutes.ago,
      context_type: "home",
      geolocation: "US-NY",
      user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
      billboard_id: billboard.id,
    )
  end

  let(:stripe_endpoint_secret) { "whsec_test_secret" }
  let(:headers) { { "HTTP_STRIPE_SIGNATURE" => stripe_signature } }
  let(:mailer_delivery) { instance_double(ActionMailer::MessageDelivery, deliver_now: true) }
  let(:notify_mailer) { instance_double(NotifyMailer, base_subscriber_role_email: mailer_delivery) }

  before do
    allow(Settings::General).to receive(:stripe_api_key).and_return(stripe_endpoint_secret)
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("STRIPE_SIGNING_SECRET").and_return(stripe_endpoint_secret)
    allow(NotifyMailer).to receive(:with).and_return(notify_mailer)
  end

  describe "POST /incoming_webhooks/stripe_events" do
    let(:stripe_signature) { "test_signature" }

    before { allow(Stripe::Webhook).to receive(:construct_event).and_return(event) }

    context "when webhook signing secret is not configured" do
      let(:payload) { { "type" => "checkout.session.completed" }.to_json }
      let(:event) { JSON.parse(payload) }

      before do
        allow(ApplicationConfig).to receive(:[]).with("STRIPE_SIGNING_SECRET").and_return("")
      end

      it "returns service unavailable without constructing the event" do
        post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        expect(response).to have_http_status(:service_unavailable)
        expect(Stripe::Webhook).not_to have_received(:construct_event)
      end
    end

    context "when signature header is missing" do
      let(:payload) { { "type" => "checkout.session.completed" }.to_json }
      let(:event) { JSON.parse(payload) }

      it "returns bad request without constructing the event" do
        post "/incoming_webhooks/stripe_events", params: payload, headers: {}
        expect(response).to have_http_status(:bad_request)
        expect(Stripe::Webhook).not_to have_received(:construct_event)
      end
    end

    context "when signature verification fails" do
      let(:payload) { { "type" => "checkout.session.completed" }.to_json }
      let(:event) { JSON.parse(payload) }

      before do
        allow(Stripe::Webhook).to receive(:construct_event)
          .and_raise(Stripe::SignatureVerificationError.new("signature mismatch detail", stripe_signature))
      end

      it "returns a generic bad request error without logging the signing secret or exception details" do
        logged_messages = []
        allow(Rails.logger).to receive(:info) { |msg| logged_messages << msg.to_s }
        allow(Rails.logger).to receive(:error) { |msg| logged_messages << msg.to_s }

        post "/incoming_webhooks/stripe_events", params: payload, headers: headers

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body).to eq("error" => "Invalid signature")
        expect(logged_messages.join("\n")).not_to include(stripe_endpoint_secret)
        expect(logged_messages.join("\n")).not_to include("signature mismatch detail")
      end
    end

    context "when payload JSON is invalid" do
      let(:payload) { "not-json" }
      let(:event) { nil }

      before do
        allow(Stripe::Webhook).to receive(:construct_event)
          .and_raise(JSON::ParserError, "unexpected token at 'not-json'")
      end

      it "returns a generic bad request error without logging parser details" do
        logged_messages = []
        allow(Rails.logger).to receive(:error) { |msg| logged_messages << msg.to_s }

        post "/incoming_webhooks/stripe_events", params: payload, headers: headers

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body).to eq("error" => "Invalid payload")
        expect(logged_messages.join("\n")).not_to include("not-json")
      end
    end

    context "when checkout.session.completed" do
      let(:payload) do
        {
          "type" => "checkout.session.completed",
          "data" => {
            "object" => {
              "payment_status" => "paid",
              "metadata" => { "user_id" => user.id.to_s }
            }
          }
        }.to_json
      end
      let(:event) { JSON.parse(payload) }

      it "grants the base_subscriber role, records conversion, and sends the role email", :aggregate_failures do
        expect do
          post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        end.to change(BillboardEvent, :count).by(1)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("status")
        expect(user.reload.roles.pluck(:name)).to include("base_subscriber")
        expect(user.current_subscriber_status).to eq("paying_subscription")

        new_ev = BillboardEvent.last
        expect(new_ev.category).to eq("conversion")
        expect(new_ev.geolocation).to eq(last_billboard_event.geolocation)
        expect(new_ev.user_agent).to eq(last_billboard_event.user_agent)
        expect(new_ev.context_type).to eq(last_billboard_event.context_type)
        expect(new_ev.billboard_id).to eq(last_billboard_event.billboard_id)

        expect(NotifyMailer).to have_received(:with).with(user: user)
        expect(NotifyMailer.with(user: user).base_subscriber_role_email).to have_received(:deliver_now)
      end

      it "skips conversion when the click is too old" do
        last_billboard_event.update!(created_at: 4.hours.ago)
        expect do
          post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        end.not_to change(BillboardEvent, :count)
      end

      it "stores stripe_id_code on the user when a customer id is present" do
        customer_event = event.deep_dup
        customer_event["data"]["object"]["customer"] = "cus_TEST123"
        allow(Stripe::Webhook).to receive(:construct_event).and_return(customer_event)
        post "/incoming_webhooks/stripe_events", params: customer_event.to_json, headers: headers
        expect(user.reload.stripe_id_code).to eq("cus_TEST123")
      end
    end

    context "when customer.subscription.updated" do
      let(:event) { subscription_updated_event(cancel_at_period_end: true) }

      def subscription_updated_event(cancel_at_period_end:)
        { "type" => "customer.subscription.updated", "data" => { "object" => {
          "metadata" => { "user_id" => user.id.to_s, "cancel_at_period_end" => cancel_at_period_end },
          "status" => "active", "items" => { "data" => [{ "price" => { "unit_amount" => 1000 } }] }
        } } }
      end

      it "adds impending cancellation role when cancel_at_period_end is true", :aggregate_failures do
        post "/incoming_webhooks/stripe_events", params: event.to_json, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("status")
        user.reload
        expect(user.roles.pluck(:name)).to include("impending_base_subscriber_cancellation")
        expect(user.current_subscriber_status).to eq("paying_subscription")
      end

      it "ensures only base_subscriber role when cancel_at_period_end is false", :aggregate_failures do
        active_event = subscription_updated_event(cancel_at_period_end: false)
        allow(Stripe::Webhook).to receive(:construct_event).and_return(active_event)
        post "/incoming_webhooks/stripe_events", params: active_event.to_json, headers: headers
        names = user.reload.roles.pluck(:name)
        expect(names).to include("base_subscriber")
        expect(names).not_to include("impending_base_subscriber_cancellation")
      end
    end

    context "when customer.subscription.deleted" do
      let(:payload) do
        {
          "type" => "customer.subscription.deleted",
          "data" => {
            "object" => {
              "metadata" => { "user_id" => user.id.to_s }
            }
          }
        }.to_json
      end
      let(:event) { JSON.parse(payload) }

      it "adds the impending_base_subscriber_cancellation role and updates status to not_subscribed",
         :aggregate_failures do
        post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("status")
        user.reload
        expect(user.roles.pluck(:name)).to include("impending_base_subscriber_cancellation")
        expect(user.current_subscriber_status).to eq("not_subscribed")
      end
    end

    context "when checkout.session.completed is unpaid" do
      let(:payload) do
        {
          "type" => "checkout.session.completed",
          "data" => {
            "object" => {
              "payment_status" => "unpaid",
              "metadata" => { "user_id" => user.id.to_s }
            }
          }
        }.to_json
      end
      let(:event) { JSON.parse(payload) }

      it "does not grant the base_subscriber role" do
        post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        expect(response).to have_http_status(:ok)
        expect(user.reload.roles.pluck(:name)).not_to include("base_subscriber")
      end
    end

    context "when checkout.session.completed is missing payment_status" do
      let(:payload) do
        {
          "type" => "checkout.session.completed",
          "data" => {
            "object" => {
              "metadata" => { "user_id" => user.id.to_s }
            }
          }
        }.to_json
      end
      let(:event) { JSON.parse(payload) }

      it "does not grant the base_subscriber role" do
        post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        expect(response).to have_http_status(:ok)
        expect(user.reload.roles.pluck(:name)).not_to include("base_subscriber")
      end
    end

    context "when checkout.session.async_payment_succeeded" do
      let(:payload) do
        {
          "type" => "checkout.session.async_payment_succeeded",
          "data" => {
            "object" => {
              "payment_status" => "paid",
              "metadata" => { "user_id" => user.id.to_s }
            }
          }
        }.to_json
      end
      let(:event) { JSON.parse(payload) }

      it "grants the base_subscriber role and sets status" do
        post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        expect(response).to have_http_status(:ok)
        expect(user.reload.roles.pluck(:name)).to include("base_subscriber")
        expect(user.current_subscriber_status).to eq("paying_subscription")
      end
    end

    context "when customer.subscription.created has an inactive status" do
      let(:payload) do
        {
          "type" => "customer.subscription.created",
          "data" => {
            "object" => {
              "status" => "incomplete",
              "metadata" => { "user_id" => user.id.to_s }
            }
          }
        }.to_json
      end
      let(:event) { JSON.parse(payload) }

      it "does not grant the base_subscriber role" do
        post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        expect(response).to have_http_status(:ok)
        expect(user.reload.roles.pluck(:name)).not_to include("base_subscriber")
        expect(user.current_subscriber_status).to eq("not_subscribed")
      end
    end

    context "when customer.subscription.updated has a canceled status" do
      let(:payload) do
        {
          "type" => "customer.subscription.updated",
          "data" => {
            "object" => {
              "status" => "canceled",
              "metadata" => { "user_id" => user.id.to_s }
            }
          }
        }.to_json
      end
      let(:event) { JSON.parse(payload) }

      it "does not grant the base_subscriber role" do
        post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        expect(response).to have_http_status(:ok)
        expect(user.reload.roles.pluck(:name)).not_to include("base_subscriber")
        expect(user.current_subscriber_status).to eq("not_subscribed")
      end
    end

    context "when customer.subscription.updated sets top-level cancel_at_period_end" do
      let(:payload) do
        {
          "type" => "customer.subscription.updated",
          "data" => {
            "object" => {
              "cancel_at_period_end" => true,
              "status" => "active",
              "metadata" => { "user_id" => user.id.to_s },
              "items" => { "data" => [{ "price" => { "unit_amount" => 1000 } }] }
            }
          }
        }.to_json
      end
      let(:event) { JSON.parse(payload) }

      it "adds the impending_base_subscriber_cancellation role" do
        post "/incoming_webhooks/stripe_events", params: payload, headers: headers
        expect(response).to have_http_status(:ok)
        expect(user.reload.roles.pluck(:name)).to include("impending_base_subscriber_cancellation")
        expect(user.current_subscriber_status).to eq("paying_subscription")
      end
    end
  end
end
