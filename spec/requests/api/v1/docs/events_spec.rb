require "rails_helper"
require "swagger_helper"
require "test_prof/recipes/rspec/let_it_be"

# rubocop:disable RSpec/EmptyExampleGroup
# rubocop:disable RSpec/VariableName

RSpec.describe "Api::V1::Docs::Events" do
  before_all { RequestStore.clear! }

  let_it_be(:admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:admin_api_secret) { create(:api_secret, user: admin) }
  let_it_be(:event, refind: true) { create(:event, published: true, type_of: :challenge) }

  describe "GET /api/events" do
    path "/api/events" do
      get "Retrieve events" do
        tags "events"
        security []
        description "Retrieve a list of events on the platform.
`start_time`, `end_time`, and `updated_at` are UTC with six fractional digits.

### Query Parameters:
- **type_of**: Filter events by their type (`live_stream`, `takeover`, `other`, `challenge`, `meetup`, `conference`).
- **status**: Filter by `published` or `draft` (`draft` requires Event admin access).
- **q**: Case-insensitive search across title, `event_name_slug`, and `event_variation_slug`.
- **organization_id**: Filter by host organization ID.
- **elevated** / **priority_elevation**: Filter by homepage sidebar elevation flags.
- **scope**: Set to `top_level` to exclude sub-events that belong to a parent event.
- **members**: Set to `true` to expand `parent_events`, `sub_events`, and `schedule` metadata inline.
- **parent_event_id**: Filter to sub-events belonging to a specific parent event ID.
- **child_event_id**: Filter to parent events containing a specific child event ID.
- **page** / **per_page**: Pagination (`page` defaults to 1; `per_page` defaults to 50, max 1000)."
        operationId "getEvents"
        produces "application/json"
        parameter name: :type_of,
                  in: :query,
                  required: false,
                  description: "Filter events by type.",
                  schema: {
                    type: :string,
                    enum: %w[live_stream takeover other challenge meetup conference]
                  }
        parameter name: :status,
                  in: :query,
                  required: false,
                  description: "Filter by publication status (`published` or `draft`; `draft` requires admin access).",
                  schema: {
                    type: :string,
                    enum: %w[published draft]
                  }
        parameter name: :q,
                  in: :query,
                  required: false,
                  description: "Search events by title or slugs.",
                  schema: { type: :string }
        parameter name: :organization_id,
                  in: :query,
                  required: false,
                  description: "Filter events by host organization ID.",
                  schema: { type: :integer }
        parameter name: :elevated,
                  in: :query,
                  required: false,
                  description: "Filter by homepage sidebar elevation.",
                  schema: { type: :boolean }
        parameter name: :priority_elevation,
                  in: :query,
                  required: false,
                  description: "Filter by priority homepage sidebar elevation.",
                  schema: { type: :boolean }
        parameter name: :scope,
                  in: :query,
                  required: false,
                  description: "Set to `top_level` to return only root events.",
                  schema: {
                    type: :string,
                    enum: %w[top_level]
                  }
        parameter name: :members,
                  in: :query,
                  required: false,
                  description: "Set to `true` to expand `sub_events`, `parent_events`, and `schedule`.",
                  schema: { type: :boolean }
        parameter name: :parent_event_id,
                  in: :query,
                  required: false,
                  description: "Filter to sub-events belonging to the given parent event ID.",
                  schema: { type: :integer }
        parameter name: :child_event_id,
                  in: :query,
                  required: false,
                  description: "Filter to parent events containing the given sub-event ID.",
                  schema: { type: :integer }
        parameter name: :page,
                  in: :query,
                  required: false,
                  description: "Pagination page number (defaults to 1).",
                  schema: { type: :integer, minimum: 1, default: 1 }
        parameter name: :per_page,
                  in: :query,
                  required: false,
                  description: "Page size (defaults to 50, capped at `API_PER_PAGE_MAX` / 1000).",
                  schema: { type: :integer, minimum: 1, maximum: 1000, default: 50 }

        response "200", "A list of events" do
          let(:type_of) { "challenge" }
          schema type: :array, items: { "$ref": "#/components/schemas/Event" }
          add_examples

          run_test!
        end
      end

      post "Create an event" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Create a new event. Requires administrator or Event resource admin privileges.
          Optionally pass `parent_event_ids`, `sub_event_ids`, or `sub_event_memberships` to link hierarchy relationships atomically.
          Supplied JSON hierarchy lists must be arrays, without null or blank entries.
          Invalid hierarchy parameters return 422 without creating the event or its memberships.

          Restricted Event resource admins can create unpublished drafts by default. Privileged attributes require the corresponding sub-permissions: `publish`, `elevate`, `broadcast`, or `manage_embed_pages`.

          Successful writes log `api_event_create` with the actor and target ids in the admin API audit log.
        DESCRIBE
        operationId "createEvent"
        consumes "application/json"
        produces "application/json"
        parameter name: :event_params,
                  in: :body,
                  description: "Event parameters to create.",
                  schema: { "$ref": "#/components/schemas/EventInput" }

        response "201", "Event created" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_params) do
            {
              event: {
                title: "Community Challenge",
                event_name_slug: "community-challenge",
                event_variation_slug: "2026",
                start_time: 1.day.from_now.iso8601,
                end_time: 2.days.from_now.iso8601,
                type_of: "challenge",
                published: true
              }
            }
          end
          schema "$ref": "#/components/schemas/Event"
          add_examples

          run_test!
        end

        response "403", "Missing required Event sub-permissions" do
          let(:restricted_admin) do
            create(:user, :without_profile, profile_image: nil).tap do |u|
              u.add_role(:single_resource_admin, Event)
              SubPermissions.update_grant(
                user: u,
                resource_type: "Event",
                sub_permissions: SubPermissions.build(allow: []),
              )
            end
          end
          let(:"api-key") { create(:api_secret, user: restricted_admin).secret }
          let(:event_params) do
            {
              event: {
                title: "Unauthorized Live Event",
                event_name_slug: "unauthorized-live",
                event_variation_slug: "2026",
                start_time: 1.day.from_now.iso8601,
                end_time: 2.days.from_now.iso8601,
                published: true
              }
            }
          end
          add_examples

          run_test!
        end

        response "422", "Invalid event hierarchy parameters" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_params) do
            {
              event: {
                title: "Community Conference",
                event_name_slug: "community-conference",
                event_variation_slug: "2026",
                start_time: 1.day.from_now.iso8601,
                end_time: 2.days.from_now.iso8601,
                sub_event_memberships: [{}]
              }
            }
          end
          schema type: :object, properties: { error: { type: :array, items: { type: :string } } }, required: %w[error]
          add_examples

          run_test!
        end
      end
    end
  end

  describe "GET /api/events/{id}" do
    path "/api/events/{id}" do
      get "Retrieve an event" do
        tags "events"
        security []
        description(<<~DESCRIBE.strip)
          Retrieve a single event by ID with visible `parent_events`, `sub_events`, and `schedule`.
          Event administrators also receive `body_markdown` and counts (including `signups_count` with `view_signups`).
          The event's `start_time`, `end_time`, and `updated_at` are UTC with six fractional digits, matching challenge schedule snapshots.
        DESCRIBE
        operationId "getEventById"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }

        response "200", "The requested event" do
          let(:id) { event.id }
          schema "$ref": "#/components/schemas/Event"
          add_examples

          run_test! do |response|
            expect(response.parsed_body.fetch("updated_at")).to eq(event.reload.updated_at.utc.iso8601(6))
          end
        end
      end

      patch "Update an event" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Update an existing event. Requires administrator or Event resource admin privileges.
          Optionally pass `parent_event_ids`, `sub_event_ids`, or `sub_event_memberships` to synchronize hierarchy relationships atomically, or `remove_cover_image` / `remove_banner_image` to clear uploaded media.
          Omit a hierarchy list to leave the corresponding memberships unchanged, or pass `[]` to clear it. Invalid hierarchy parameters return 422 without saving event or membership changes.
          Supplied JSON hierarchy lists must be arrays, without null or blank entries.

          Restricted Event resource admins can edit unpublished drafts and unpublish live events (`published: false` with no other edits); publishing, editing published events, enabling elevation, configuring or editing active broadcasts, and setting page delegation require the matching sub-permissions (`publish`, `elevate`, `broadcast`, `manage_embed_pages`).

          Successful writes log `api_event_update` with the actor and target ids in the admin API audit log.
        DESCRIBE
        operationId "updateEvent"
        consumes "application/json"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event to update.",
                  schema: { type: :integer }
        parameter name: :event_params,
                  in: :body,
                  description: "Event parameters to update.",
                  schema: { "$ref": "#/components/schemas/EventInput" }

        response "200", "Event updated" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { event.id }
          let(:event_params) do
            {
              event: {
                title: "Updated Challenge Title"
              }
            }
          end
          schema "$ref": "#/components/schemas/Event"
          add_examples

          run_test!
        end

        response "422", "Invalid event hierarchy parameters" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { event.id }
          let(:event_params) { { event: { sub_event_memberships: [{}] } } }
          schema type: :object, properties: { error: { type: :array, items: { type: :string } } }, required: %w[error]
          add_examples

          run_test!
        end
      end

      delete "Delete an event" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Delete an event. Requires administrator privileges or an Event resource admin grant with the `delete` sub-permission.

          Successful writes log `api_event_destroy` with the actor and target ids in the admin API audit log.
        DESCRIBE
        operationId "deleteEvent"
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event to delete.",
                  schema: { type: :integer }

        response "204", "Event deleted" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { event.id }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "Event Admin Actions (fork, end_broadcast, signups, billboards)" do
    path "/api/events/{id}/fork" do
      post "Fork an event into a new draft" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Clone an existing event (including tags and parent memberships) into a new draft event. Optionally pass `event` overrides in the request body.
          Privileged fields from the source event are cleared automatically when the caller lacks the corresponding sub-permissions.
          Invalid hierarchy overrides return 422 without creating the forked event or its memberships.
          Omit `parent_event_ids` to inherit parent memberships, or pass `[]` to omit them. Supplied JSON hierarchy lists must be arrays, without null or blank entries.

          Successful writes log `api_event_fork` in the admin API audit log.
        DESCRIBE
        operationId "forkEvent"
        consumes "application/json"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "ID of the source event to fork.",
                  schema: { type: :integer }
        parameter name: :event_params,
                  in: :body,
                  required: false,
                  description: "Optional overrides for the forked event.",
                  schema: { "$ref": "#/components/schemas/EventInput" }

        response "201", "Event forked" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { event.id }
          let(:event_params) { { event: { title: "Forked Challenge", event_variation_slug: "2027" } } }
          schema "$ref": "#/components/schemas/Event"
          add_examples

          run_test! do |response|
            expect(response.parsed_body).to include("title" => "Forked Challenge", "published" => false)
          end
        end

        response "422", "Invalid event hierarchy parameters" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { event.id }
          let(:event_params) { { event: { parent_event_ids: nil } } }
          schema type: :object, properties: { error: { type: :array, items: { type: :string } } }, required: %w[error]
          add_examples

          run_test!
        end
      end
    end

    path "/api/events/{id}/end_broadcast" do
      patch "Manually end an active event broadcast" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Set `broadcast_ended_at` to the current timestamp and enqueue `Events::ManageBroadcastBillboardsWorker` to deactivate broadcast billboards.
          Requires administrator privileges or an Event resource admin grant with the `broadcast` sub-permission.

          Successful writes log `api_event_end_broadcast` in the admin API audit log.
        DESCRIBE
        operationId "endEventBroadcast"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }

        response "200", "Broadcast ended" do
          let(:"api-key") { admin_api_secret.secret }
          let(:broadcast_event) { create(:event, published: true, manual_broadcast_end: true) }
          let(:id) { broadcast_event.id }
          schema "$ref": "#/components/schemas/Event"
          add_examples

          run_test!
        end
      end
    end

    path "/api/events/{id}/signups" do
      get "Retrieve signups for an event" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Retrieve paginated signups and reminder notification status for an event.
          Requires administrator privileges or an Event resource admin grant with the `view_signups` sub-permission.
        DESCRIBE
        operationId "getEventSignups"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }
        parameter name: :page, in: :query, required: false,
                  description: "Page number.",
                  schema: { type: :integer, minimum: 1 }
        parameter name: :per_page, in: :query, required: false,
                  description: "Results per page (default 50, max 200).",
                  schema: { type: :integer, minimum: 1, maximum: 200 }

        response "200", "Paginated event signups" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { event.id }

          before { create(:event_signup, event: event, user: create(:user, :without_profile, profile_image: nil)) }

          schema "$ref": "#/components/schemas/EventSignupsResponse"
          add_examples

          run_test!
        end
      end
    end
  end

  describe "Event Billboards" do
    path "/api/events/{id}/billboards" do
      get "Retrieve generated billboards for an event" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Retrieve broadcast billboards generated for an event.
          Requires administrator or Event resource admin privileges.
        DESCRIBE
        operationId "getEventBillboards"
        produces "application/json"
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }

        response "200", "Event broadcast billboards" do
          let(:"api-key") { admin_api_secret.secret }
          let(:id) { event.id }

          before { create(:billboard, event: event, name: "Event Broadcast Banner") }

          schema type: :array, items: { "$ref": "#/components/schemas/EventBillboard" }
          add_examples

          run_test!
        end
      end
    end
  end

  describe "Event Memberships" do
    let_it_be(:conference, refind: true) { create(:event, published: true, type_of: :conference, title: "Summit 2026") }
    let_it_be(:livestream) { create(:event, published: true, type_of: :live_stream, title: "Opening Keynote") }
    let_it_be(:second_stream) { create(:event, published: true, type_of: :live_stream, title: "Closing Panel") }
    let_it_be(:membership, refind: true) do
      create(:event_membership, parent_event: conference, child_event: livestream,
                                position: 0, role: "Keynote", featured: true)
    end

    path "/api/events/{event_id}/memberships" do
      get "Retrieve event hierarchy memberships and schedule" do
        tags "events"
        security []
        description "Retrieve an event's parent events, sub-events, and live/upcoming/past schedule hero resolution."
        operationId "getEventMemberships"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }

        response "200", "Event hierarchy memberships" do
          let(:event_id) { conference.id }
          schema "$ref": "#/components/schemas/EventMembershipsResponse"
          add_examples

          run_test!
        end
      end

      post "Attach a sub-event to a parent event" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Attach an existing event as a sub-event of the given parent event. Requires administrator or Event resource admin privileges (and the `publish` sub-permission when the parent event is published).
          Enforces self-reference, duplicate, cycle, and maximum depth safeguards.

          Successful writes log `api_event_membership_create` in the admin API audit log.
        DESCRIBE
        operationId "createEventMembership"
        consumes "application/json"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the parent event.",
                  schema: { type: :integer }
        parameter name: :membership_params, in: :body,
                  description: "Sub-event membership attributes.",
                  schema: { "$ref": "#/components/schemas/EventMembershipInput" }

        response "201", "Event membership created" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:membership_params) do
            {
              event_membership: {
                child_event_id: second_stream.id,
                position: 1,
                role: "Panel",
                featured: false
              }
            }
          end
          schema "$ref": "#/components/schemas/EventMembership"
          add_examples

          run_test!
        end
      end
    end

    path "/api/events/{event_id}/memberships/{id}" do
      patch "Update a sub-event membership" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Update ordering, track/role label, or featured flag on a sub-event membership. Requires administrator or Event resource admin privileges (and the `publish` sub-permission when the parent event is published).

          Successful writes log `api_event_membership_update` in the admin API audit log.
        DESCRIBE
        operationId "updateEventMembership"
        consumes "application/json"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the parent event.",
                  schema: { type: :integer }
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event membership.",
                  schema: { type: :integer }
        parameter name: :membership_params, in: :body,
                  description: "Updated membership attributes.",
                  schema: { "$ref": "#/components/schemas/EventMembershipInput" }

        response "200", "Event membership updated" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:id) { membership.id }
          let(:membership_params) do
            {
              event_membership: {
                position: 0,
                role: "Main Stage Keynote",
                featured: true
              }
            }
          end
          schema "$ref": "#/components/schemas/EventMembership"
          add_examples

          run_test!
        end

        response "422", "Invalid event membership position" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:id) { membership.id }
          let(:membership_params) { { event_membership: { position: 2_147_483_648 } } }
          schema type: :object, properties: { error: { type: :array, items: { type: :string } } }, required: %w[error]
          add_examples

          run_test! do
            expect(membership.reload.position).to eq(0)
          end
        end
      end

      delete "Detach a sub-event from a parent event" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Remove the membership link between a parent event and a sub-event without deleting either event. Requires administrator or Event resource admin privileges (and the `publish` sub-permission when the parent event is published).

          Successful writes log `api_event_membership_destroy` in the admin API audit log.
        DESCRIBE
        operationId "deleteEventMembership"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the parent event.",
                  schema: { type: :integer }
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event membership.",
                  schema: { type: :integer }

        response "204", "Event membership deleted" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:id) { membership.id }
          add_examples

          run_test!
        end
      end
    end

    path "/api/events/{event_id}/memberships/{id}/reorder" do
      patch "Reorder a sub-event membership up or down" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Atomically move a sub-event membership one slot `up` or `down` within its parent event. Requires administrator or Event resource admin privileges (and the `publish` sub-permission when the parent event is published).

          Successful writes log `api_event_membership_reorder` in the admin API audit log.
        DESCRIBE
        operationId "reorderEventMembership"
        consumes "application/json"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the parent event.",
                  schema: { type: :integer }
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event membership.",
                  schema: { type: :integer }
        parameter name: :reorder_params, in: :body,
                  description: "Reorder direction (`up` or `down`).",
                  schema: {
                    type: :object,
                    properties: { direction: { type: :string, enum: %w[up down] } },
                    required: %w[direction]
                  }

        response "200", "Updated event memberships schedule" do
          let(:"api-key") { admin_api_secret.secret }
          let!(:second_membership) do
            create(:event_membership, parent_event: conference, child_event: second_stream, position: 1)
          end
          let(:event_id) { conference.id }
          let(:id) { second_membership.id }
          let(:reorder_params) { { direction: "up" } }
          schema "$ref": "#/components/schemas/EventMembershipsResponse"
          add_examples

          run_test!
        end
      end
    end
  end

  describe "Event Pages" do
    let_it_be(:conference, refind: true) { create(:event, published: true, type_of: :conference, title: "Summit 2026") }
    let_it_be(:schedule_page, refind: true) do
      create(:page, event: conference, slug: conference.page_slug_for("schedule"), title: "Schedule", position: 1)
    end
    let_it_be(:speakers_page, refind: true) do
      create(:page, event: conference, slug: conference.page_slug_for("speakers"), title: "Speakers", position: 2)
    end

    path "/api/events/{event_id}/pages" do
      get "Retrieve pages owned by an event" do
        tags "events"
        security []
        description(<<~DESCRIBE.strip)
          Retrieve markdown/showcase pages for a published event, or filter by `kind=embed` / `kind=all`
          when authenticated as an Event administrator.
        DESCRIBE
        operationId "getEventPages"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }
        parameter name: :kind, in: :query, required: false,
                  description: "Filter kind (`markdown`, `embed`, or `all`; `embed` and `all` require admin access).",
                  schema: { type: :string, enum: %w[markdown embed all] }

        response "200", "List of event pages" do
          let(:event_id) { conference.id }
          schema type: :array, items: { "$ref": "#/components/schemas/EventPage" }
          add_examples

          run_test!
        end
      end

      post "Create a page for an event" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Create a markdown page, optional showcase (`readme`) page (`kind=showcase`), or sandboxed `embed_html` page (`kind=embed` or `template=embed_html`) scoped to the event.
          Requires Event admin privileges. Mutating pages on a published event requires the `publish` sub-permission; creating `embed_html` pages requires `manage_embed_pages`.

          Successful writes log `api_event_page_create` in the admin API audit log.
        DESCRIBE
        operationId "createEventPage"
        consumes "application/json"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }
        parameter name: :kind, in: :query, required: false,
                  description: "Optional page kind (`showcase` or `embed`).",
                  schema: { type: :string, enum: %w[showcase embed] }
        parameter name: :page_params, in: :body,
                  description: "Event page attributes.",
                  schema: { "$ref": "#/components/schemas/EventPageInput" }

        response "201", "Event page created" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:page_params) do
            {
              page: {
                title: "FAQ",
                slug_suffix: "faq",
                description: "Frequently asked questions",
                body_markdown: "## FAQ\n\nAll answers here."
              }
            }
          end
          schema "$ref": "#/components/schemas/EventPage"
          add_examples

          run_test!
        end
      end
    end

    path "/api/events/{event_id}/pages/preview" do
      post "Preview markdown or sandboxed embed HTML for an event page" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Render a preview of `body_markdown` or sandboxed `body_html`
          (`body_html` requires the `manage_embed_pages` sub-permission).
        DESCRIBE
        operationId "previewEventPage"
        consumes "application/json"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }
        parameter name: :preview_params, in: :body,
                  description: "Markdown or HTML body to preview.",
                  schema: {
                    type: :object,
                    properties: {
                      body_markdown: { type: :string },
                      body_html: { type: :string }
                    }
                  }

        response "200", "Rendered preview HTML" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:preview_params) { { body_markdown: "## Live Preview" } }
          schema type: :object, properties: { processed_html: { type: :string } }
          add_examples

          run_test!
        end
      end
    end

    path "/api/events/{event_id}/pages/{id}" do
      get "Retrieve a single event page" do
        tags "events"
        security []
        description(<<~DESCRIBE.strip)
          Retrieve a single page belonging to an event.
          Draft event pages and `embed_html` pages require Event admin access.
        DESCRIBE
        operationId "getEventPage"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event page.",
                  schema: { type: :integer }

        response "200", "The requested event page" do
          let(:event_id) { conference.id }
          let(:id) { schedule_page.id }
          schema "$ref": "#/components/schemas/EventPage"
          add_examples

          run_test!
        end
      end

      patch "Update an event page" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Update an event page. Requires Event admin privileges (plus `publish` when the event is published and `manage_embed_pages` for `embed_html` pages).

          Successful writes log `api_event_page_update` in the admin API audit log.
        DESCRIBE
        operationId "updateEventPage"
        consumes "application/json"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event page.",
                  schema: { type: :integer }
        parameter name: :page_params, in: :body,
                  description: "Updated event page attributes.",
                  schema: { "$ref": "#/components/schemas/EventPageInput" }

        response "200", "Event page updated" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:id) { schedule_page.id }
          let(:page_params) { { page: { title: "Updated Schedule" } } }
          schema "$ref": "#/components/schemas/EventPage"
          add_examples

          run_test!
        end
      end

      delete "Delete an event page" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Delete an event page. Requires Event admin privileges (plus `publish` when the event is published and `manage_embed_pages` for `embed_html` pages).

          Successful writes log `api_event_page_destroy` in the admin API audit log.
        DESCRIBE
        operationId "deleteEventPage"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event page.",
                  schema: { type: :integer }

        response "204", "Event page deleted" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:id) { schedule_page.id }
          add_examples

          run_test!
        end
      end
    end

    path "/api/events/{event_id}/pages/{id}/reorder" do
      patch "Reorder a custom event markdown page up or down" do
        tags "events"
        description(<<~DESCRIBE.strip)
          Move a non-showcase markdown page one slot `up` or `down`. Requires Event admin privileges (plus `publish` when the event is published).

          Successful writes log `api_event_page_reorder` in the admin API audit log.
        DESCRIBE
        operationId "reorderEventPage"
        consumes "application/json"
        produces "application/json"
        parameter name: :event_id, in: :path, required: true,
                  description: "ID of the event.",
                  schema: { type: :integer }
        parameter name: :id, in: :path, required: true,
                  description: "ID of the event page.",
                  schema: { type: :integer }
        parameter name: :reorder_params, in: :body,
                  description: "Reorder direction (`up` or `down`).",
                  schema: {
                    type: :object,
                    properties: { direction: { type: :string, enum: %w[up down] } },
                    required: %w[direction]
                  }

        response "200", "Reordered list of event markdown pages" do
          let(:"api-key") { admin_api_secret.secret }
          let(:event_id) { conference.id }
          let(:id) { speakers_page.id }
          let(:reorder_params) { { direction: "up" } }
          schema type: :array, items: { "$ref": "#/components/schemas/EventPage" }
          add_examples

          run_test!
        end
      end
    end
  end
end

# rubocop:enable RSpec/VariableName
# rubocop:enable RSpec/EmptyExampleGroup
