require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Api::V1::Events" do
  before_all { RequestStore.clear! }

  let_it_be(:super_admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:admin_api_secret) { create(:api_secret, user: super_admin) }
  let_it_be(:regular_user) do
    create(:user, :without_profile, profile_image: nil, name: "Jane Doe", username: "janedoe",
                                    email: "private-jane@example.com")
  end
  let_it_be(:user_api_secret) { create(:api_secret, user: regular_user) }
  let_it_be(:restricted_admin) do
    create(:user, :without_profile, profile_image: nil).tap { |u| u.add_role(:single_resource_admin, Event) }
  end
  let_it_be(:restricted_admin_secret) { create(:api_secret, user: restricted_admin) }

  let(:v1_accept) { "application/vnd.forem.api-v1+json" }
  let(:admin_headers) { api_headers_for(super_admin) }
  let(:user_headers) { api_headers_for(regular_user) }

  def api_headers_for(user, json: true)
    secret = case user
             when super_admin then admin_api_secret.secret
             when regular_user then user_api_secret.secret
             when restricted_admin then restricted_admin_secret.secret
             else create(:api_secret, user: user).secret
             end
    headers = { "Accept" => v1_accept, "api-key" => secret }
    headers["Content-Type"] = "application/json" if json
    headers
  end

  # Mutates the shared restricted_admin grant in place; do not interleave headers from multiple calls.
  def restricted_event_admin(*clauses)
    SubPermissions.update_grant(
      user: restricted_admin,
      resource_type: "Event",
      sub_permissions: SubPermissions.build(allow: clauses),
    )
    restricted_admin
  end

  describe "V1 routing, filtering, pagination, and admin show fields" do
    let_it_be(:org) { create(:organization) }
    let_it_be(:published_event) do
      create(
        :event,
        title: "AI Summit London",
        event_name_slug: "ai-summit",
        event_variation_slug: "london-2026",
        published: true,
        elevated: true,
        priority_elevation: true,
        organization: org,
        body_markdown: "## Full Schedule\n\nDetails here.",
      )
    end
    let_it_be(:draft_event) do
      create(
        :event,
        title: "Hidden Workshop",
        event_name_slug: "hidden-workshop",
        event_variation_slug: "2026",
        published: false,
      )
    end

    it "serves /api/events on V1 without V0 deprecation warning and supports admin filters and pagination",
       :aggregate_failures do
      get "/api/events", params: { q: "summit", status: "published", organization_id: org.id,
                                   elevated: "true", priority_elevation: "true" },
                         headers: admin_headers

      expect(response).to have_http_status(:ok)
      expect(response.headers["Warning"]).to be_nil
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body.pluck("id")).to eq([published_event.id])

      get "/api/events", params: { status: "draft" }, headers: admin_headers
      expect(response.parsed_body.pluck("id")).to eq([draft_event.id])

      get "/api/events", params: { status: "draft" }, headers: { "Accept" => v1_accept }
      expect(response.parsed_body).to eq([])

      get "/api/events", params: { page: 1, per_page: 1 }, headers: admin_headers
      expect(response.parsed_body.size).to eq(1)
    end

    it "caps unpaginated V0, V1, and admin lists at 50 rows and supports explicit pagination",
       :aggregate_failures do
      expect(Api::EventsController::DEFAULT_PER_PAGE).to eq(50)
      stub_const("Api::EventsController::DEFAULT_PER_PAGE", 3)

      now = Time.current
      rows = Array.new(4) do |i|
        {
          title: "Bulk Event #{i}",
          event_name_slug: "bulk-event-#{i}",
          event_variation_slug: "2026",
          published: true,
          start_time: now + 1.day,
          end_time: now + 2.days,
          type_of: Event.type_ofs.fetch("conference"),
          created_at: now + i.seconds,
          updated_at: now + i.seconds
        }
      end
      Event.insert_all!(rows)

      get "/api/events", headers: { "Accept" => v1_accept }
      expect(response).to have_http_status(:ok)
      page_one_ids = response.parsed_body.pluck("id")
      expect(page_one_ids.size).to eq(3)

      get "/api/events", params: { page: "", per_page: "" }, headers: { "Accept" => v1_accept }
      expect(response.parsed_body.pluck("id")).to eq(page_one_ids)

      get "/api/events", headers: { "Accept" => "application/json" }
      expect(response.parsed_body.pluck("id")).to eq(page_one_ids)

      get "/api/events", headers: admin_headers
      expect(response.parsed_body.size).to eq(3)

      get "/api/events", params: { page: 2 }, headers: { "Accept" => v1_accept }
      page_two_ids = response.parsed_body.pluck("id")
      expect(page_two_ids.size).to eq(2) # 4 bulk + 1 published_event from outer let_it_be
      expect(page_one_ids & page_two_ids).to be_empty

      get "/api/events", params: { per_page: 10 }, headers: { "Accept" => v1_accept }
      expect(response.parsed_body.size).to eq(5)

      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return("2")
      get "/api/events", headers: { "Accept" => v1_accept }
      expect(response.parsed_body.size).to eq(2)

      allow(ApplicationConfig).to receive(:[]).with("API_PER_PAGE_MAX").and_return("")
      get "/api/events", headers: { "Accept" => v1_accept }
      expect(response.parsed_body.size).to eq(3)
    end

    it "returns body_markdown and admin counts to admins, omitting signups_count without view_signups",
       :aggregate_failures do
      create(:event_signup, event: published_event, user: regular_user)

      get "/api/events/#{published_event.id}", headers: { "Accept" => v1_accept }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).not_to have_key("body_markdown")
      expect(response.parsed_body).not_to have_key("signups_count")

      get "/api/events/#{published_event.id}", headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["body_markdown"]).to eq("## Full Schedule\n\nDetails here.")
      expect(response.parsed_body["signups_count"]).to eq(1)
      expect(response.parsed_body["pages_count"]).to eq(0)
      expect(response.parsed_body["billboards_count"]).to eq(0)
      expect(response.parsed_body["tagged_articles_count"]).to eq(0)

      restricted_headers = api_headers_for(restricted_event_admin)
      get "/api/events/#{published_event.id}", headers: restricted_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["body_markdown"]).to eq("## Full Schedule\n\nDetails here.")
      expect(response.parsed_body).not_to have_key("signups_count")
    end
  end

  describe "media removal flags via PATCH /api/events/:id" do
    let(:image_file) { fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png") }
    let(:second_image_file) { fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png") }
    let(:event) { create(:event, published: false, cover_image: image_file, banner_image: second_image_file) }

    it "removes cover_image and banner_image when flags are passed", :aggregate_failures do
      expect(event.cover_image).to be_present
      expect(event.banner_image).to be_present

      patch "/api/events/#{event.id}",
            params: { event: { remove_cover_image: true, remove_banner_image: true } }.to_json,
            headers: admin_headers

      expect(response).to have_http_status(:ok)
      event.reload
      expect(event.cover_image.file).to be_nil
      expect(event.banner_image.file).to be_nil
    end
  end

  describe "POST /api/events/:id/fork" do
    let_it_be(:draft_parent) { create(:event, published: false, type_of: :conference) }
    let_it_be(:published_parent) { create(:event, published: true, type_of: :conference) }
    let_it_be(:source_event) do
      create(
        :event,
        title: "Global Summit 2026",
        event_name_slug: "global-summit",
        event_variation_slug: "2026",
        published: true,
        elevated: true,
        priority_elevation: true,
        broadcast_config: :global_broadcast,
        manual_broadcast_end: true,
        tag_list: "ruby, rails",
      )
    end

    before_all do
      create(:event_membership, parent_event: draft_parent, child_event: source_event)
      create(:event_membership, parent_event: published_parent, child_event: source_event)
    end

    before { Audit::Subscribe.listen :admin_api }

    after { Audit::Subscribe.forget :admin_api }

    it "forks an event into a draft with auto-generated variation slug and audit log", :aggregate_failures do
      post "/api/events/#{source_event.id}/fork", headers: admin_headers

      expect(response).to have_http_status(:created)
      body = response.parsed_body
      expect(body["title"]).to eq("Global Summit 2026")
      expect(body["event_variation_slug"]).to eq("2026-copy")
      expect(body["published"]).to be(false)
      expect(body["tag_list"]).to contain_exactly("ruby", "rails")
      expect(body["parent_event_ids"]).to contain_exactly(draft_parent.id, published_parent.id)

      log = AuditLog.last
      expect(log.slug).to eq("api_event_fork")
      expect(log.data).to eq(
        "action" => "api_event_fork", "event_id" => body["id"], "source_event_id" => source_event.id,
      )
    end

    it "rejects explicit null parent overrides instead of dropping inherited parents", :aggregate_failures do
      expect do
        post "/api/events/#{source_event.id}/fork",
             params: { event: { parent_event_ids: nil } }.to_json,
             headers: admin_headers
      end.not_to change { [Event.count, EventMembership.count] }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(source_event.reload.parent_events.ids).to contain_exactly(draft_parent.id, published_parent.id)
    end

    it "accepts an explicit empty parent list instead of inheriting parents", :aggregate_failures do
      post "/api/events/#{source_event.id}/fork",
           params: { event: { parent_event_ids: [] } }.to_json,
           headers: admin_headers

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["parent_event_ids"]).to be_empty
    end

    it "strips privileged source fields for restricted admins and enforces explicit overrides", :aggregate_failures do
      restricted_headers = api_headers_for(restricted_event_admin)

      post "/api/events/#{source_event.id}/fork", headers: restricted_headers
      expect(response).to have_http_status(:created)
      body = response.parsed_body
      expect(body["published"]).to be(false)
      expect(body["elevated"]).to be(false)
      expect(body["priority_elevation"]).to be(false)
      expect(body["broadcast_config"]).to eq("no_broadcast")
      expect(body["manual_broadcast_end"]).to be(false)
      expect(body["parent_event_ids"]).to eq([draft_parent.id])

      post "/api/events/#{source_event.id}/fork",
           params: { event: { published: true, event_variation_slug: "2027" } }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to include(SubPermissions.clause_label("Event", "publish"))
    end
  end

  describe "PATCH /api/events/:id/end_broadcast" do
    let(:event) { create(:event, published: true, manual_broadcast_end: true, broadcast_ended_at: nil) }

    before { Audit::Subscribe.listen :admin_api }
    after { Audit::Subscribe.forget :admin_api }

    it "ends broadcast, enqueues billboard worker, audits, and enforces broadcast clause", :aggregate_failures do
      allow(Events::ManageBroadcastBillboardsWorker).to receive(:perform_async)

      restricted_headers = api_headers_for(restricted_event_admin("publish"))
      patch "/api/events/#{event.id}/end_broadcast", headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to include(SubPermissions.clause_label("Event", "broadcast"))
      expect(event.reload.broadcast_ended_at).to be_nil

      broadcaster_headers = api_headers_for(restricted_event_admin("broadcast"))
      patch "/api/events/#{event.id}/end_broadcast", headers: broadcaster_headers
      expect(response).to have_http_status(:ok)
      expect(event.reload.broadcast_ended_at).to be_within(2.seconds).of(Time.current)
      expect(Events::ManageBroadcastBillboardsWorker).to have_received(:perform_async).once
      expect(AuditLog.last.slug).to eq("api_event_end_broadcast")
    end
  end

  describe "GET /api/events/:id/signups" do
    let(:event) { create(:event, published: true) }
    let(:attendee) { regular_user }

    before { create(:event_signup, event: event, user: attendee) }

    it "enforces view_signups clause and returns paginated signups without private emails", :aggregate_failures do
      get "/api/events/#{event.id}/signups", headers: user_headers
      expect(response).to have_http_status(:unauthorized)

      restricted_headers = api_headers_for(restricted_event_admin("publish"))
      get "/api/events/#{event.id}/signups", headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body["error"]).to include(SubPermissions.clause_label("Event", "view_signups"))

      viewer_headers = api_headers_for(restricted_event_admin("view_signups"))
      get "/api/events/#{event.id}/signups", params: { page: 1, per_page: 10 }, headers: viewer_headers
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      body = response.parsed_body
      expect(body["event_id"]).to eq(event.id)
      expect(body["total_count"]).to eq(1)
      expect(body["signups"].first["user"]).to include(
        "id" => attendee.id, "username" => "janedoe", "name" => "Jane Doe",
      )
      expect(body["signups"].first["user"]).not_to have_key("email")
      expect(response.body).not_to include("private-jane@example.com")
    end
  end

  describe "GET /api/events/:id/billboards" do
    let(:event) { create(:event, published: true) }
    let!(:billboard) { create(:billboard, event: event, name: "Stream Feed Banner", placement_area: "feed_first") }

    it "returns event billboards to Event admins and blocks regular users", :aggregate_failures do
      get "/api/events/#{event.id}/billboards", headers: user_headers
      expect(response).to have_http_status(:unauthorized)

      restricted_headers = api_headers_for(restricted_event_admin)
      get "/api/events/#{event.id}/billboards", headers: restricted_headers
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body.first).to include(
        "id" => billboard.id,
        "event_id" => event.id,
        "name" => "Stream Feed Banner",
        "placement_area" => "feed_first",
      )
    end
  end

  describe "fine-grained Event sub-permissions on CRUD" do
    let(:draft_payload) do
      {
        event: {
          title: "Draft Meetup",
          event_name_slug: "draft-meetup",
          event_variation_slug: "2026",
          start_time: 1.day.from_now.iso8601,
          end_time: 2.days.from_now.iso8601,
          type_of: "meetup",
          published: false
        }
      }
    end

    before { Audit::Subscribe.listen :admin_api }
    after { Audit::Subscribe.forget :admin_api }

    it "allows restricted baseline draft creation, draft edits, and pure unpublish takedown", :aggregate_failures do
      restricted_headers = api_headers_for(restricted_event_admin)

      post "/api/events", params: draft_payload.to_json, headers: restricted_headers
      expect(response).to have_http_status(:created)
      draft_id = response.parsed_body["id"]

      patch "/api/events/#{draft_id}",
            params: { event: { title: "Updated Draft Meetup" } }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:ok)
      expect(Event.find(draft_id).title).to eq("Updated Draft Meetup")

      live_event = create(:event, published: true)
      patch "/api/events/#{live_event.id}",
            params: { event: { published: false } }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:ok)
      expect(live_event.reload.published).to be(false)
    end

    it "requires publish permission when the normalized hierarchy actually changes", :aggregate_failures do
      live_event = create(:event, published: true)
      first = create(:event_membership, parent_event: live_event, position: 0)
      second = create(:event_membership, parent_event: live_event, position: 1)
      restricted_headers = api_headers_for(restricted_event_admin)
      entries = [{ child_event_id: first.child_event_id.to_s }, { child_event_id: first.child_event_id },
                 { child_event_id: second.child_event_id }]

      patch "/api/events/#{live_event.id}",
            params: { event: { sub_event_memberships: entries } }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:ok)
      expect(second.reload.position).to eq(1)

      entries.last[:position] = "2"
      patch "/api/events/#{live_event.id}",
            params: { event: { sub_event_memberships: entries } }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(second.reload.position).to eq(1)

      patch "/api/events/#{live_event.id}",
            params: { event: { sub_event_memberships: entries } }.to_json,
            headers: api_headers_for(restricted_event_admin("publish"))
      expect(response).to have_http_status(:ok)
      expect(second.reload.position).to eq(2)
    end

    it "blocks missing clauses with 403 and no audit entry, and allows once granted", :aggregate_failures do
      restricted_headers = api_headers_for(restricted_event_admin)
      page = create(:page)

      # Create with gated flags blocked
      post "/api/events",
           params: { event: draft_payload[:event].merge(published: true, elevated: true,
                                                        broadcast_config: "global_broadcast",
                                                        delegate_to_page: true, page_id: page.id) }.to_json,
           headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(AuditLog.where(category: AuditLog::ADMIN_API_AUDIT_LOG_CATEGORY)).not_to exist

      # Delete blocked without delete clause
      target = create(:event, published: false)
      delete "/api/events/#{target.id}", headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(Event.exists?(target.id)).to be(true)

      # Single-clause grants unlock only their own draft settings (enable broadcast last so prior edits do not
      # require broadcast permission).
      elevate_headers = api_headers_for(restricted_event_admin("elevate"))
      patch "/api/events/#{target.id}",
            params: { event: { priority_elevation: true } }.to_json,
            headers: elevate_headers
      expect(response).to have_http_status(:ok)
      expect(target.reload.priority_elevation).to be(true)

      embed_headers = api_headers_for(restricted_event_admin("manage_embed_pages"))
      patch "/api/events/#{target.id}",
            params: { event: { delegate_to_page: true, page_id: page.id } }.to_json,
            headers: embed_headers
      expect(response).to have_http_status(:ok)
      expect(target.reload).to have_attributes(delegate_to_page: true, page_id: page.id)

      broadcast_headers = api_headers_for(restricted_event_admin("broadcast"))
      patch "/api/events/#{target.id}",
            params: { event: { broadcast_config: "tagged_broadcast", manual_broadcast_end: true } }.to_json,
            headers: broadcast_headers
      expect(response).to have_http_status(:ok)
      expect(target.reload).to have_attributes(broadcast_config: "tagged_broadcast", manual_broadcast_end: true)

      # Grant delete clause -> delete succeeds
      deleter_headers = api_headers_for(restricted_event_admin("delete"))
      delete "/api/events/#{target.id}", headers: deleter_headers
      expect(response).to have_http_status(:no_content)
      expect(Event.exists?(target.id)).to be(false)
    end
  end

  describe "event speakers API sync and serialization" do
    let_it_be(:speaker_user) do
      create(:user, :without_profile, profile_image: nil, name: "Aaron Patterson", username: "tenderlove")
    end
    let_it_be(:spam_user) { create(:user, :spam, :without_profile, profile_image: nil) }

    it "creates, serializes, updates, and clears normalized speakers with admin/public field scoping",
       :aggregate_failures do
      payload = {
        event: {
          title: "RailsConf Keynote",
          event_name_slug: "railsconf-keynote",
          event_variation_slug: "2026",
          start_time: 1.day.from_now.iso8601,
          end_time: 2.days.from_now.iso8601,
          type_of: "conference",
          published: true,
          speakers: [
            {
              display_name: "Aaron Patterson",
              user_id: speaker_user.id,
              role: "Keynote",
              match_confidence: 0.985,
              source_speaker_key: "talks:speaker:1"
            },
            { display_name: "Guest Speaker", user_id: spam_user.id },
            { name: "Unlinked Speaker" },
          ]
        }
      }

      post "/api/events", params: payload.to_json, headers: admin_headers
      expect(response).to have_http_status(:created)
      event_id = response.parsed_body["id"]
      admin_speakers = response.parsed_body["speakers"]
      expect(admin_speakers.map { |s| [s["display_name"], s["status"], s["position"]] }).to eq(
        [
          ["Aaron Patterson", "suggested", 0],
          ["Guest Speaker", "suggested", 1],
          ["Unlinked Speaker", "unclaimed", 2],
        ],
      )
      expect(admin_speakers.first["match_confidence"]).to eq(0.985)
      expect(admin_speakers.first["source_speaker_key"]).to eq("talks:speaker:1")

      # Public show includes active user profile, hides spam user and internal match metadata
      get "/api/events/#{event_id}", headers: { "Accept" => "application/vnd.forem.api-v1+json" }
      expect(response).to have_http_status(:ok)
      public_speakers = response.parsed_body["speakers"]
      expect(public_speakers.first["user"]).to include("id" => speaker_user.id, "username" => "tenderlove")
      expect(public_speakers.first).not_to have_key("match_confidence")
      expect(public_speakers.first).not_to have_key("source_speaker_key")
      expect(public_speakers[1]["user"]).to be_nil
      expect(public_speakers[1]["user_id"]).to be_nil
      expect(public_speakers[1]["status"]).to eq("unclaimed")

      # Omitting speakers leaves existing speakers intact
      patch "/api/events/#{event_id}", params: { event: { title: "Updated Keynote" } }.to_json, headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(Event.find(event_id).event_speakers.count).to eq(3)

      # Passing empty array clears speakers
      patch "/api/events/#{event_id}", params: { event: { speakers: [] } }.to_json, headers: admin_headers
      expect(response).to have_http_status(:ok)
      expect(Event.find(event_id).event_speakers.count).to eq(0)
    end

    it "rolls back preserving existing speakers on invalid payloads and enforces publish/broadcast clauses",
       :aggregate_failures do
      live_event = create(:event, title: "Live Talk", published: true)
      create(:event_speaker, event: live_event, display_name: "Existing Speaker")
      restricted_headers = api_headers_for(restricted_event_admin)

      patch "/api/events/#{live_event.id}",
            params: { event: { published: false, speakers: [{ display_name: "Sneak" }] } }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(live_event.reload.published).to be(true)
      expect(live_event.event_speakers.pluck(:display_name)).to eq(["Existing Speaker"])

      broadcast_event = create(:event, title: "Broadcast Talk", published: false, broadcast_config: :global_broadcast)
      create(:event_speaker, event: broadcast_event, display_name: "Host Speaker")
      patch "/api/events/#{broadcast_event.id}",
            params: { event: { speakers: [{ display_name: "Changed" }] } }.to_json,
            headers: restricted_headers
      expect(response).to have_http_status(:forbidden)
      expect(broadcast_event.event_speakers.reload.pluck(:display_name)).to eq(["Host Speaker"])

      # Representative raw-JSON & transaction-rollback cases; full scalar/type matrix lives in event_speaker_spec.rb.
      [
        [{ title: "Rollback Null Roster", speakers: nil }, ["Speakers must be an array"]],
        [{ title: "Rollback Mixed Null Entry", speakers: [nil, { display_name: "Ada" }] }, ["must be an object"]],
        [
          { title: "Rollback Bool Pos", speakers: [{ display_name: "Ada", position: false }] },
          ["Invalid speaker position"],
        ],
        [
          {
            title: "Rollback Non-Scalar Fields",
            speakers: [{ display_name: "Ada", user_id: { id: 42 }, position: [2] }]
          },
          ["Invalid speaker user_id", "Invalid speaker position"],
        ],
      ].each do |bad_event, expected_errors|
        patch "/api/events/#{live_event.id}", params: { event: bad_event }.to_json, headers: admin_headers
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"].join).to include(*expected_errors)
        expect(live_event.reload.title).to eq("Live Talk")
        expect(live_event.event_speakers.reload.pluck(:display_name)).to eq(["Existing Speaker"])
      end

      post "/api/events/#{live_event.id}/fork",
           params: { event: { event_variation_slug: "2027", speakers: [{ display_name: "Fork Speaker" }] } }.to_json,
           headers: admin_headers
      expect(response).to have_http_status(:created)
      expect(response.parsed_body["speakers"].pluck("display_name")).to eq(["Fork Speaker"])
    end
  end
end
