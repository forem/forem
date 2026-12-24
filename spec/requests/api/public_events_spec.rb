require "rails_helper"

RSpec.describe "Public Events API" do
  shared_examples "public event reads" do |controller, accept|
    let(:headers) { { "Accept" => accept } }
    let!(:challenge) { create(:event, published: true, type_of: :challenge) }
    let!(:other_event) { create(:event, published: true, type_of: :meetup) }

    before do
      create(:event, published: false, type_of: :challenge)
      allow(controller).to receive(:internal_methods).and_wrap_original { |original| original.call | [:fork] }
      controller.clear_action_methods!
    end

    after { controller.clear_action_methods! }

    it "lists published events" do
      get "/api/events", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to contain_exactly(challenge.id, other_event.id)
    end

    it "filters published events by type" do
      get "/api/events", params: { type_of: "challenge" }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([challenge.id])
    end

    it "returns a published event by ID" do
      get "/api/events/#{challenge.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => challenge.id, "type_of" => "challenge")
    end

    it "returns the same exact UTC schedule as the queued CDP snapshot" do
      FeatureFlag.enable(:challenge_schedule_cdp_push)
      allow(Trackable::Registry).to receive(:active_names).and_return([:customerio_cdp])
      challenge.update!(
        start_time: Time.iso8601("2026-12-20T07:00:00.123456-05:00"),
        end_time: Time.iso8601("2026-12-21T07:00:00.654321-05:00"),
        updated_at: Time.iso8601("2026-12-18T14:01:02.345678Z"),
      )
      snapshot = Trackable::DispatchWorker.jobs.last.fetch("args").fetch(3)
      timestamps = {
        "start_time" => snapshot.fetch("start_time"),
        "end_time" => snapshot.fetch("end_time"),
        "updated_at" => snapshot.fetch("schedule_version")
      }
      expect(timestamps).to eq(
        "start_time" => "2026-12-20T12:00:00.123456Z",
        "end_time" => "2026-12-21T12:00:00.654321Z",
        "updated_at" => "2026-12-18T14:01:02.345678Z",
      )

      get "/api/events", params: { type_of: "challenge" }, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.sole.slice(*timestamps.keys)).to eq(timestamps)

      get "/api/events/#{challenge.id}", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.slice(*timestamps.keys)).to eq(timestamps)
    end
  end

  context "with V0 when fork is an internal action name" do
    include_examples "public event reads", Api::V0::EventsController, "application/json"
  end

  context "with V1 when fork is an internal action name" do
    include_examples "public event reads", Api::V1::EventsController, "application/vnd.forem.api-v1+json"
  end
end
