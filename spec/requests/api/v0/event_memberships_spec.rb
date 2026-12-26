require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V0::EventMemberships and Event Hierarchy API" do
  before_all { RequestStore.clear! }

  let_it_be(:admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:admin_api_secret) { create(:api_secret, user: admin) }
  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user_api_secret) { create(:api_secret, user: user) }

  let(:admin_headers) { { "api-key" => admin_api_secret.secret, "content-type" => "application/json" } }
  let(:user_headers) { { "api-key" => user_api_secret.secret, "content-type" => "application/json" } }

  let_it_be(:conference, refind: true) do
    create(:event, type_of: :conference, title: "ForemConf 2026", published: true,
                   start_time: 1.day.ago, end_time: 2.days.from_now)
  end
  let_it_be(:live_stream, refind: true) do
    create(:event, type_of: :live_stream, title: "Live Keynote", published: true,
                   start_time: 30.minutes.ago, end_time: 1.hour.from_now)
  end
  let_it_be(:upcoming_stream, refind: true) do
    create(:event, type_of: :live_stream, title: "Upcoming Workshop", published: true,
                   start_time: 3.hours.from_now, end_time: 4.hours.from_now)
  end
  let_it_be(:draft_stream, refind: true) do
    create(:event, type_of: :live_stream, title: "Draft Backstage Stream", published: false,
                   start_time: 10.minutes.ago, end_time: 1.hour.from_now)
  end

  before_all do
    create(:event_membership, parent_event: conference, child_event: live_stream,
                              position: 0, role: "Keynote", featured: true)
    create(:event_membership, parent_event: conference, child_event: upcoming_stream, position: 1, role: "Workshop")
    create(:event_membership, parent_event: conference, child_event: draft_stream, position: 2, role: "Backstage")
  end

  describe "GET /api/events/:event_id/memberships" do
    it "returns visible sub-events and live hero schedule for guests without leaking drafts" do
      get "/api/events/#{conference.id}/memberships"

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["event_id"]).to eq(conference.id)
      expect(json["hero_state"]).to eq("live")
      expect(json["hero_sub_event"]["id"]).to eq(live_stream.id)
      expect(json["live_sub_events"].pluck("id")).to eq([live_stream.id])
      expect(json["upcoming_sub_events"].pluck("id")).to eq([upcoming_stream.id])
      expect(json["sub_events"].pluck("id")).to contain_exactly(live_stream.id, upcoming_stream.id)
    end

    it "includes draft sub-events for administrators" do
      get "/api/events/#{conference.id}/memberships", headers: admin_headers

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["sub_events"].pluck("id")).to contain_exactly(live_stream.id, upcoming_stream.id, draft_stream.id)
    end

    it "returns 404 when a guest requests memberships of a draft event" do
      get "/api/events/#{draft_stream.id}/memberships"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST /api/events/:event_id/memberships" do
    let_it_be(:new_session, refind: true) do
      create(:event, type_of: :live_stream, title: "Lightning Talks", published: true)
    end

    before { Audit::Subscribe.listen :admin_api }
    after { Audit::Subscribe.forget :admin_api }

    it "blocks unauthenticated and regular users" do
      post "/api/events/#{conference.id}/memberships",
           params: { event_membership: { child_event_id: new_session.id } }.to_json,
           headers: { "content-type" => "application/json" }
      expect(response).to have_http_status(:unauthorized)

      post "/api/events/#{conference.id}/memberships",
           params: { event_membership: { child_event_id: new_session.id } }.to_json,
           headers: user_headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "allows admins to attach a sub-event and logs an audit entry" do
      payload = {
        event_membership: { child_event_id: new_session.id, role: "Lightning", featured: true }
      }.to_json

      expect do
        post "/api/events/#{conference.id}/memberships", params: payload, headers: admin_headers
      end.to change(EventMembership, :count).by(1)

      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to include(
        "child_event_id" => new_session.id,
        "role" => "Lightning",
        "featured" => true,
      )
      expect(response.parsed_body.dig("child_event", "title")).to eq("Lightning Talks")

      log = AuditLog.last
      expect(log.slug).to eq("api_event_membership_create")
      expect(log.data).to include("event_id" => conference.id, "child_event_id" => new_session.id)
    end

    it "rejects self-reference, duplicates, and circular hierarchies with 422" do
      post "/api/events/#{conference.id}/memberships",
           params: { event_membership: { child_event_id: conference.id } }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)

      post "/api/events/#{conference.id}/memberships",
           params: { event_membership: { child_event_id: live_stream.id } }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)

      post "/api/events/#{live_stream.id}/memberships",
           params: { event_membership: { child_event_id: conference.id } }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"].join).to include("circular")
    end
  end

  describe "PATCH and DELETE /api/events/:event_id/memberships/:id" do
    let(:membership) { EventMembership.find_by!(parent_event: conference, child_event: upcoming_stream) }

    before { Audit::Subscribe.listen :admin_api }
    after { Audit::Subscribe.forget :admin_api }

    it "updates role, position, and featured status and logs audit entry" do
      patch "/api/events/#{conference.id}/memberships/#{membership.id}",
            params: { event_membership: { role: "Main Stage", position: 0, featured: true } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:ok)
      expect(membership.reload).to have_attributes(role: "Main Stage", position: 0, featured: true)
      expect(AuditLog.last.slug).to eq("api_event_membership_update")
    end

    it "detaches the membership without deleting the underlying child event" do
      expect do
        delete "/api/events/#{conference.id}/memberships/#{membership.id}", headers: admin_headers
      end.to change(EventMembership, :count).by(-1)

      expect(response).to have_http_status(:no_content)
      expect(Event.exists?(upcoming_stream.id)).to be(true)
      expect(AuditLog.last.slug).to eq("api_event_membership_destroy")
    end
  end

  describe "GET /api/events hierarchy filters and expanded payloads" do
    it "supports scope=top_level, parent_event_id, and child_event_id filters" do
      get "/api/events", params: { scope: "top_level" }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([conference.id])

      get "/api/events", params: { parent_event_id: conference.id }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to contain_exactly(live_stream.id, upcoming_stream.id)

      get "/api/events", params: { child_event_id: live_stream.id }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([conference.id])
    end

    it "applies combined parent_event_id and child_event_id filters independently" do
      leaf = create(:event, type_of: :live_stream, title: "Breakout Room", published: true)
      create(:event_membership, parent_event: upcoming_stream, child_event: leaf)

      get "/api/events", params: { parent_event_id: conference.id, child_event_id: leaf.id }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.pluck("id")).to eq([upcoming_stream.id])
    end

    it "expands hierarchy and schedule summaries when members=true" do
      get "/api/events", params: { scope: "top_level", members: "true" }
      expect(response).to have_http_status(:ok)
      conf_json = response.parsed_body.first
      expect(conf_json["sub_event_ids"]).to eq([live_stream.id, upcoming_stream.id])
      expect(conf_json.dig("schedule", "hero_state")).to eq("live")
      expect(conf_json.dig("schedule", "hero_sub_event", "id")).to eq(live_stream.id)
    end

    it "includes parent_events, sub_events, and schedule on GET /api/events/:id" do
      get "/api/events/#{live_stream.id}"
      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["parent_event_ids"]).to eq([conference.id])
      expect(json["parent_events"].first["id"]).to eq(conference.id)
    end
  end

  describe "atomic hierarchy syncing via POST / PATCH /api/events" do
    it "creates a sub-event linked to parent_event_ids atomically" do
      payload = {
        event: {
          title: "New Sub Session",
          event_name_slug: "foremconf-2026",
          event_variation_slug: "sub-session",
          type_of: "live_stream",
          start_time: 5.hours.from_now.iso8601,
          end_time: 6.hours.from_now.iso8601,
          published: false,
          parent_event_ids: [conference.id]
        }
      }.to_json

      expect do
        post "/api/events", params: payload, headers: admin_headers
      end.to change(Event, :count).by(1).and change(EventMembership, :count).by(1)

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["parent_event_ids"]).to eq([conference.id])
    end

    it "rolls back event creation if parent_event_ids contains a nonexistent event" do
      payload = {
        event: {
          title: "Broken Sub Session",
          event_name_slug: "foremconf-2026",
          event_variation_slug: "broken-session",
          start_time: 5.hours.from_now.iso8601,
          end_time: 6.hours.from_now.iso8601,
          parent_event_ids: [999_999]
        }
      }.to_json

      expect do
        post "/api/events", params: payload, headers: admin_headers
      end.not_to change(Event, :count)

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "updates sub_event_memberships atomically and rolls back on cycle" do
      patch "/api/events/#{conference.id}",
            params: {
              event: {
                sub_event_memberships: [
                  { child_event_id: upcoming_stream.id, position: 0, role: "Closing Keynote", featured: true },
                ]
              }
            }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:ok)
      expect(conference.reload.sub_events).to eq([upcoming_stream])
      expect(conference.child_event_memberships.first).to have_attributes(role: "Closing Keynote", featured: true)

      patch "/api/events/#{upcoming_stream.id}",
            params: { event: { sub_event_ids: [conference.id] } }.to_json,
            headers: admin_headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(upcoming_stream.reload.sub_events).to be_empty
    end

    {
      "a nonnumeric position" => ->(id) { { child_event_id: id, position: "not-an-integer" } },
      "a fractional position" => ->(id) { { child_event_id: id, position: 1.5 } },
      "a boolean position" => ->(id) { { child_event_id: id, position: true } },
      "a false position" => ->(id) { { child_event_id: id, position: false } },
      "a negative position" => ->(id) { { child_event_id: id, position: -1 } },
      "an out-of-range position" => ->(id) { { child_event_id: id, position: 2_147_483_648 } },
      "an array position" => ->(id) { { child_event_id: id, position: [3] } },
      "an empty array position" => ->(id) { { child_event_id: id, position: [] } },
      "an object position" => ->(id) { { child_event_id: id, position: { value: 3 } } },
      "a missing child ID" => ->(_id) { { position: 3 } },
      "an object child ID" => ->(id) { { child_event_id: { id: id } } },
      "an out-of-range child ID" => ->(_id) { { child_event_id: 9_223_372_036_854_775_808 } },
      "an array role" => ->(id) { { child_event_id: id, role: ["Workshop"] } },
      "an object featured flag" => ->(id) { { child_event_id: id, featured: { enabled: true } } },
      "an array entry" => ->(id) { [id] }
    }.each do |description, entry_builder|
      it "rejects #{description} without changing the existing hierarchy", :aggregate_failures do
        parent = create(:event)
        create(:event_membership, parent_event: parent, child_event: conference)
        original_title = conference.title
        original_memberships = conference.child_event_memberships.ordered.pluck(:id, :child_event_id, :position, :role,
                                                                                :featured)

        patch "/api/events/#{conference.id}",
              params: {
                event: {
                  title: "New title",
                  parent_event_ids: [],
                  sub_event_memberships: [entry_builder.call(upcoming_stream.id)]
                }
              }.to_json,
              headers: admin_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to be_present
        expect(conference.reload.title).to eq(original_title)
        expect(conference.parent_events.ids).to eq([parent.id])
        expect(conference.child_event_memberships.ordered.pluck(:id, :child_event_id, :position, :role, :featured))
          .to eq(original_memberships)
      end
    end

    hierarchy_keys = %i[parent_event_ids sub_event_ids sub_event_memberships]
    {
      "null" => ->(_id) {},
      "an array with null" => ->(_id) { [nil] },
      "a blank string" => ->(_id) { "" },
      "an array with a blank string" => ->(_id) { [""] },
      "a scalar ID" => ->(id) { id },
      "an array with a null and an ID" => ->(id) { [nil, id] }
    }.each do |description, list_builder|
      hierarchy_keys.each do |key|
        it "rejects #{description} for #{key} without changing the hierarchy", :aggregate_failures do
          parent = create(:event)
          create(:event_membership, parent_event: parent, child_event: conference)
          original_title = conference.title
          id = key == :parent_event_ids ? parent.id : upcoming_stream.id
          event_params = { title: "New title" }
          event_params[key] = list_builder.call(id)

          patch "/api/events/#{conference.id}",
                params: { event: event_params }.to_json,
                headers: admin_headers

          expect(response).to have_http_status(:unprocessable_entity)
          expect(conference.reload.title).to eq(original_title)
          expect(conference.parent_events.ids).to eq([parent.id])
          expect(conference.sub_events.ids).to contain_exactly(live_stream.id, upcoming_stream.id, draft_stream.id)
        end
      end
    end

    it "rejects an object in place of a sub-event membership array", :aggregate_failures do
      patch "/api/events/#{conference.id}",
            params: { event: { sub_event_memberships: { child_event_id: upcoming_stream.id } } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(conference.reload.sub_events.ids).to contain_exactly(live_stream.id, upcoming_stream.id, draft_stream.id)
    end

    it "rejects a null entry alongside a valid sub-event membership", :aggregate_failures do
      patch "/api/events/#{conference.id}",
            params: { event: { sub_event_memberships: [nil, { child_event_id: upcoming_stream.id }] } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(conference.reload.sub_events.ids).to contain_exactly(live_stream.id, upcoming_stream.id, draft_stream.id)
    end

    it "rejects an invalid child ID list even when memberships are also supplied", :aggregate_failures do
      patch "/api/events/#{conference.id}",
            params: {
              event: { sub_event_memberships: [{ child_event_id: upcoming_stream.id }], sub_event_ids: nil }
            }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(conference.reload.sub_events.ids).to contain_exactly(live_stream.id, upcoming_stream.id, draft_stream.id)
    end

    %i[parent_event_ids sub_event_ids].each do |key|
      it "rejects out-of-range IDs in #{key}", :aggregate_failures do
        parent = create(:event)
        create(:event_membership, parent_event: parent, child_event: conference)
        patch "/api/events/#{conference.id}",
              params: { event: { key => [9_223_372_036_854_775_808] } }.to_json,
              headers: admin_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to include(
          I18n.t("models.event_membership.invalid_event_id", value: "9223372036854775808"),
        )
        expect(conference.reload.parent_events.ids).to eq([parent.id])
        expect(conference.sub_events.ids).to contain_exactly(live_stream.id, upcoming_stream.id, draft_stream.id)
      end
    end

    it "accepts the largest stored membership position", :aggregate_failures do
      entries = [{ child_event_id: upcoming_stream.id, position: EventMembership::MAX_POSITION }]
      patch "/api/events/#{conference.id}",
            params: { event: { sub_event_memberships: entries } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:ok)
      expect(conference.reload.child_event_memberships.first.position).to eq(EventMembership::MAX_POSITION)
    end

    it "rejects structured IDs in parent_event_ids and sub_event_ids", :aggregate_failures do
      parent = create(:event)
      create(:event_membership, parent_event: parent, child_event: conference)
      %i[parent_event_ids sub_event_ids].each do |key|
        patch "/api/events/#{conference.id}",
              params: { event: { key => [{ id: parent.id }] } }.to_json,
              headers: admin_headers

        expect(response).to have_http_status(:unprocessable_entity)
        expect(conference.reload.parent_events.ids).to eq([parent.id])
        expect(conference.sub_events.ids).to contain_exactly(live_stream.id, upcoming_stream.id, draft_stream.id)
      end
    end

    it "preserves valid ID forms, default positions, omitted lists, and explicit clearing", :aggregate_failures do
      parent = create(:event)
      create(:event_membership, parent_event: parent, child_event: conference)
      patch "/api/events/#{conference.id}",
            params: {
              event: {
                parent_event_ids: [parent.id.to_s],
                sub_event_memberships: [
                  { event_id: upcoming_stream.id.to_s, position: "3" },
                  live_stream.id.to_s,
                  { id: draft_stream.id.to_s, position: "" },
                ]
              }
            }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:ok)
      expect(conference.reload.parent_events.ids).to eq([parent.id])
      expect(conference.child_event_memberships.ordered.pluck(:child_event_id, :position))
        .to eq([[live_stream.id, 1], [draft_stream.id, 2], [upcoming_stream.id, 3]])

      patch "/api/events/#{conference.id}",
            params: { event: { title: "Updated title" } }.to_json,
            headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(conference.reload.parent_events.ids).to eq([parent.id])
      expect(conference.sub_events.ids).to contain_exactly(live_stream.id, upcoming_stream.id, draft_stream.id)

      patch "/api/events/#{conference.id}",
            params: { event: { parent_event_ids: [], sub_event_memberships: [] } }.to_json,
            headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(conference.reload.parent_events).to be_empty
      expect(conference.sub_events).to be_empty
    end

    it "preserves blank parent ID placeholders in form submissions", :aggregate_failures do
      parent = create(:event)
      patch "/api/events/#{conference.id}",
            params: { event: { parent_event_ids: ["", parent.id.to_s] } },
            headers: admin_headers.except("content-type")

      expect(response).to have_http_status(:ok)
      expect(conference.reload.parent_events.ids).to eq([parent.id])
    end

    it "rejects an explicit null list when creating an event", :aggregate_failures do
      expect do
        post "/api/events",
             params: {
               event: {
                 title: "Invalid conference",
                 event_name_slug: "invalid-conference",
                 event_variation_slug: "2026",
                 start_time: 1.hour.from_now.iso8601,
                 end_time: 2.hours.from_now.iso8601,
                 parent_event_ids: [conference.id],
                 sub_event_memberships: nil
               }
             }.to_json,
             headers: admin_headers
      end.not_to change { [Event.count, EventMembership.count] }

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rolls back event creation if a sub-event membership omits its child ID", :aggregate_failures do
      expect do
        post "/api/events",
             params: {
               event: {
                 title: "Invalid conference",
                 event_name_slug: "invalid-conference",
                 event_variation_slug: "2026",
                 start_time: 1.hour.from_now.iso8601,
                 end_time: 2.hours.from_now.iso8601,
                 parent_event_ids: [conference.id],
                 sub_event_memberships: [{ position: 1 }]
               }
             }.to_json,
             headers: admin_headers
      end.not_to change { [Event.count, EventMembership.count] }

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "allows reversing a parent-child relationship atomically in a single update" do
      parent = create(:event, title: "Event E", published: true)
      child = create(:event, title: "Event C", published: true)
      create(:event_membership, parent_event: parent, child_event: child)

      patch "/api/events/#{parent.id}",
            params: { event: { parent_event_ids: [child.id], sub_event_ids: [] } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:ok)
      expect(parent.reload.parent_events).to eq([child])
      expect(parent.sub_events).to be_empty
    end
  end
end
