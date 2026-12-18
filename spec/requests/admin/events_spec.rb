require "rails_helper"
require "requests/shared_examples/event_super_admin"

RSpec.describe "Admin::Events" do
  let(:regular_user) { create(:user) }

  describe "GET /admin/content_manager/events" do
    context "when logged in as an admin" do
      include_context "with a signed-in super admin for events"

      it "renders the index template with the admin layout" do
        create(:event)
        get admin_events_path
        expect(response).to have_http_status(:success)
        expect(response.body).to include("admin-events-page")
        expect(response.body).to include("crayons-layout--admin")
      end

      it "preserves filters when switching between flat and hierarchy views", :aggregate_failures do
        event = create(:event, :unpublished, title: "Meet the maintainers", type_of: :meetup)
        filters = { q: "maintainers", type_of: "meetup", status: "draft" }
        get admin_events_path(**filters, view: "flat")

        doc = Nokogiri::HTML(response.body)
        views = doc.at_css(".admin-events-view")
        expect(views.at_css("a[aria-current]")["href"]).to eq(admin_events_path(**filters, view: "flat"))
        expect(views.at_css("a:first-child")["href"]).to eq(admin_events_path(**filters, view: "hierarchy"))
        expect(doc.at_css(".admin-event-manage")["href"]).to eq(admin_event_path(event))
        expect(doc.at_css("#admin-events-toggle-all")).to be_nil
      end

      it "trims heavy event columns when rendering the hierarchy index" do
        parent_event = create(:event, full_details: "Heavy parent details")
        child_event = create(:event, full_details: "Heavy child details")
        create(:event_membership, parent_event: parent_event, child_event: child_event)

        event_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql].to_s
          event_queries << sql if sql.include?('FROM "events"') && sql.exclude?("COUNT(")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get admin_events_path
        end

        expect(response).to have_http_status(:success)
        expect(event_queries).not_to be_empty
        expect(event_queries).to all(satisfy { |sql| sql.exclude?('"events".*') && sql.exclude?('"full_details"') })
      end
    end

    context "when logged in as a normal user" do
      before { login_as(regular_user) }

      it "denies access" do
        expect do
          get admin_events_path
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when logged in as a resource admin for Event" do
      let(:event_admin) { create(:user) }

      before do
        event_admin.add_role(:single_resource_admin, Event)
        login_as(event_admin)
      end

      it "renders the index template with the admin layout" do
        create(:event)
        get admin_events_path
        expect(response).to have_http_status(:success)
        expect(response.body).to include("admin-events-page")
        expect(response.body).to include("crayons-layout--admin")
      end
    end

    context "when logged in as a resource admin for a different resource" do
      let(:other_admin) { create(:user) }

      before do
        other_admin.add_role(:single_resource_admin, Article)
        login_as(other_admin)
      end

      it "denies access" do
        expect do
          get admin_events_path
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "GET /admin/content_manager/events/:id" do
    let(:event) { create(:event) }

    context "when logged in as an admin" do
      include_context "with a signed-in super admin for events"

      it "renders the show template and details when there are signups" do
        user1 = create(:user, name: "Alice Smith", username: "alicesmith")
        user2 = create(:user, name: "Bob Jones", username: "bobjones")
        signup1 = create(:event_signup, event: event, user: user1)
        signup1.update_columns(notified_1_day_before: true, notified_1_hour_before: false)
        signup2 = create(:event_signup, event: event, user: user2)
        signup2.update_columns(notified_1_day_before: false, notified_1_hour_before: true)

        get admin_event_path(event)
        expect(response).to have_http_status(:success)
        expect(response.body).to include(event.title, "Alice Smith", "@alicesmith", "Bob Jones", "@bobjones")
        expect(response.body).to include("1 Day Before", "1 Hour Before")
      end

      it "renders full_details when present on the event" do
        event.update!(full_details: "Detailed breakdown of agenda, speakers, and schedule")

        get admin_event_path(event)
        expect(response).to have_http_status(:success)
        expect(response.body).to include("Detailed breakdown of agenda, speakers, and schedule")
      end

      it "links the management sections and gives each session its own controls", :aggregate_failures do
        2.times { |i| create(:event_membership, parent_event: event, child_event: create(:event), position: i) }

        get admin_event_path(event)
        doc = Nokogiri::HTML(response.body)
        links = doc.css(".admin-event-jump-nav a").pluck("href")
        expect(links).to include("#event-signups", "#event-hierarchy", "#event-pages")
        links.each { |target| expect(doc.css(target).size).to eq(1) }
        fields = doc.css('.admin-event-memberships input[type="checkbox"]')
        expect(fields.pluck("id").compact.uniq.size).to eq(2)
        expect(doc.css(".admin-event-membership__order button[disabled]").size).to eq(2)
      end

      it "renders the show template with fallback message when there are no signups" do
        get admin_event_path(event)
        expect(response).to have_http_status(:success)
        expect(response.body).to include(event.title)
        expect(response.body).to include("No signups for this event yet.")
      end

      it "omits the stream preview when a broadcast has no URL" do
        event.update!(primary_stream_url: nil)

        get admin_event_path(event)

        expect(Nokogiri::HTML(response.body).at_css("#toggle-stream-btn")).to be_nil
      end

      it "sanitizes unsafe external banner_image_url values and matches sub-event label for/id on show" do
        event.update!(data: { "banner_image_url" => "javascript:alert(1)" })
        create(:event, title: "Candidate Sub Event")

        get admin_event_path(event)
        expect(response).to have_http_status(:success)
        expect(response.body).not_to include('src="javascript:alert(1)"')
        expect(response.body).not_to include('href="javascript:alert(1)"')
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css('label[for="attach-sub-event-select"]')).to be_present
        expect(doc.at_css("select#attach-sub-event-select")).to be_present
      end

      it "sanitizes unsafe external banner_image_url values and wires branding anchor and label ids on edit" do
        event.update!(data: { "banner_image_url" => "javascript:alert(1)" })

        get edit_admin_event_path(event)
        expect(response).to have_http_status(:success)
        expect(response.body).not_to include('src="javascript:alert(1)"')
        expect(response.body).not_to include('href="javascript:alert(1)"')
        edit_doc = Nokogiri::HTML(response.body)
        expect(edit_doc.at_css("section#branding")).to be_present
        expect(edit_doc.at_css('label[for="event_name_slug_input"]')).to be_present
        expect(edit_doc.at_css('label[for="event_variation_slug_input"]')).to be_present
        expect(edit_doc.at_css('label[for="admin-event-color-hex"]')).to be_present
      end

      it "coalesces view queries and trims heavy columns on show" do
        org = create(:organization, name: "Host Org")
        event.update!(organization: org)
        parent = create(:event, title: "Parent Summit")
        child = create(:event, title: "Child Talk")
        create(:event_membership, parent_event: parent, child_event: event)
        create(:event_membership, parent_event: event, child_event: child)
        create(:page, event: event, template: "contained", title: "Showcase Page",
                      slug: "events/#{event.event_name_slug}/#{event.event_variation_slug}/showcase")
        create(:page, event: event, template: "embed_html", title: "Embed Page",
                      slug: "events/#{event.event_name_slug}/#{event.event_variation_slug}/embed/widget",
                      body_html: "<div>embed</div>", body_markdown: nil)
        create(:billboard, event: event, name: "Event Banner")
        create(:event_signup, event: event, user: create(:user, name: "Signup Member", username: "signupmember"))
        create(:event_signup, event: event, user: create(:user, name: "Second Member", username: "secondmember"))

        queries = []
        callback = lambda do |*, payload|
          next if payload[:name] == "SCHEMA" || payload[:cached]

          queries << payload[:sql].to_s
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get admin_event_path(event)
        end

        expect(response).to have_http_status(:success)
        expect(response.body).to include("Host Org", "Parent Summit", "Child Talk",
                                         "Showcase Page", "Embed Page", "Event Banner",
                                         "Signup Member", "Second Member")

        page_queries = queries.select { |sql| sql.include?('FROM "pages"') }
        billboard_queries = queries.select { |sql| sql.include?('FROM "display_ads"') }
        signup_queries = queries.select { |sql| sql.include?('FROM "event_signups"') }
        signup_user_queries = queries.select { |sql| sql.include?('FROM "users"') && sql.include?("IN (") }

        expect(page_queries.size).to eq(1)
        expect(page_queries.first).not_to include('"pages".*')
        expect(billboard_queries.size).to eq(1)
        expect(billboard_queries.first).not_to include('"display_ads".*')
        expect(signup_queries.size).to eq(1)
        expect(signup_user_queries).to be_present.and(all(satisfy { |sql| sql.exclude?('"users".*') }))
      end
    end

    context "when logged in as a normal user" do
      before { login_as(regular_user) }

      it "denies access" do
        expect do
          get admin_event_path(event)
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "POST /admin/content_manager/events" do
    include_context "with a signed-in super admin for events"

    let(:valid_attributes) do
      {
        title: "Test Admin Event",
        description: "Testing admin creation",
        event_name_slug: "test-admin",
        event_variation_slug: "v1",
        start_time: 1.day.from_now,
        end_time: 2.days.from_now,
        published: true
      }
    end

    it "creates a new Event" do
      expect do
        post admin_events_path, params: { event: valid_attributes }
      end.to change(Event, :count).by(1)

      expect(response).to redirect_to(admin_events_path)
      expect(Event.last.event_name_slug).to eq("test-admin")
    end

    context "with invalid parameters" do
      let(:invalid_attributes) { valid_attributes.merge(title: "") }

      it "does not create a new event and returns unprocessable_entity with an error message" do
        expect do
          post admin_events_path, params: { event: invalid_attributes }
        end.not_to change(Event, :count)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.body).to include("prohibited this event from being saved")
      end
    end

    context "with manual_broadcast_end config" do
      let(:attributes_with_manual) { valid_attributes.merge(manual_broadcast_end: true) }

      it "permits and sets the manual_broadcast_end flag" do
        post admin_events_path, params: { event: attributes_with_manual }
        expect(Event.last.manual_broadcast_end).to be(true)
      end
    end

    context "with elevated config" do
      let(:attributes_with_elevated) { valid_attributes.merge(elevated: true) }

      it "permits and sets the elevated flag" do
        post admin_events_path, params: { event: attributes_with_elevated }
        expect(Event.last.elevated).to be(true)
      end
    end

    context "with priority_elevation config" do
      let(:attributes_with_priority_elevation) { valid_attributes.merge(priority_elevation: true) }

      it "permits priority_elevation, auto-enables elevated, and shows the indicator in admin views",
         :aggregate_failures do
        post admin_events_path, params: { event: attributes_with_priority_elevation }
        created = Event.last
        expect(created.priority_elevation).to be(true)
        expect(created.elevated).to be(true)

        get admin_event_path(created)
        expect(response.body).to include(I18n.t("views.admin.events.show.priority_elevated"))

        get admin_events_path
        expect(response.body).to include(I18n.t("views.admin.events.index.priority_elevated"))
      end
    end

    context "with cover_image" do
      let(:image_file) { fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png") }
      let(:attributes_with_cover) { valid_attributes.merge(cover_image: image_file) }

      it "permits and uploads the cover image" do
        post admin_events_path, params: { event: attributes_with_cover }
        expect(Event.last.cover_image).to be_present
      end
    end

    context "with banner_image" do
      let(:image_file) { fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png") }
      let(:attributes_with_banner) { valid_attributes.merge(banner_image: image_file) }

      it "permits and uploads the wide banner image separately from cover_image" do
        post admin_events_path, params: { event: attributes_with_banner }
        created = Event.last
        expect(created.banner_image).to be_present
        expect(created.cover_image.file).to be_nil
      end
    end

    context "with full_details config" do
      let(:attributes_with_details) do
        valid_attributes.merge(full_details: "Comprehensive agenda and agent context notes")
      end

      it "permits and sets the full_details attribute" do
        post admin_events_path, params: { event: attributes_with_details }
        expect(Event.last.full_details).to eq("Comprehensive agenda and agent context notes")
      end
    end

    context "with bg_color_hex" do
      let(:attributes_with_hex) { valid_attributes.merge(bg_color_hex: "#7C3AED") }

      it "permits and sets the bg_color_hex" do
        post admin_events_path, params: { event: attributes_with_hex }
        expect(Event.last.bg_color_hex).to eq("#7C3AED")
      end
    end

    context "with allow_articles toggle" do
      let(:attributes_with_toggles) do
        valid_attributes.merge(allow_articles: true)
      end

      it "permits and sets allow_articles" do
        post admin_events_path, params: { event: attributes_with_toggles }
        expect(Event.last.allow_articles).to be(true)
      end
    end
  end

  describe "PATCH /admin/content_manager/events/:id" do
    let(:event) { create(:event) }

    context "when logged in as an admin" do
      include_context "with a signed-in super admin for events"

      it "keeps the original public link and editor navigation on validation errors", :aggregate_failures do
        patch admin_event_path(event), params: { event: { event_name_slug: "" } }

        expect(response).to have_http_status(:unprocessable_entity)
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css('.admin-event-form [role="alert"]')).to be_present
        expect(doc.at_css(".admin-events-actions a")["href"]).to eq(event.path)
        expect(doc.css(".admin-event-jump-nav a").pluck("href")).to include("#publishing", "#schedule")
      end

      it "updates the event title, cover image, bg_color_hex, and full_details" do
        image_file = fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png")
        patch admin_event_path(event), params: {
          event: {
            title: "Updated Event Title",
            cover_image: image_file,
            bg_color_hex: "#0D9488",
            full_details: "Updated comprehensive agenda details"
          }
        }

        expect(response).to redirect_to(admin_events_path)
        expect(event.reload.title).to eq("Updated Event Title")
        expect(event.cover_image).to be_present
        expect(event.bg_color_hex).to eq("#0D9488")
        expect(event.full_details).to eq("Updated comprehensive agenda details")
      end

      it "removes the cover image when remove_cover_image is submitted" do
        image_file = fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png")
        event.update!(cover_image: image_file)
        expect(event.reload.cover_image).to be_present

        patch admin_event_path(event), params: { event: { remove_cover_image: "1" } }

        expect(response).to redirect_to(admin_events_path)
        expect(event.reload.cover_image.file).to be_nil
      end

      it "uploads and removes the banner image independently of cover_image" do
        image_file = fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png")
        patch admin_event_path(event), params: { event: { banner_image: image_file } }

        expect(response).to redirect_to(admin_events_path)
        expect(event.reload.banner_image).to be_present
        expect(event.cover_image.file).to be_nil

        patch admin_event_path(event), params: { event: { remove_banner_image: "1" } }

        expect(response).to redirect_to(admin_events_path)
        expect(event.reload.banner_image.file).to be_nil
      end

      it "updates allow_articles toggle and displays count on show" do
        patch admin_event_path(event), params: { event: { allow_articles: true } }

        expect(response).to redirect_to(admin_events_path)
        expect(event.reload.allow_articles).to be(true)

        get admin_event_path(event)
        expect(response).to have_http_status(:success)
        expect(response.body).to include("Allow Articles", "Enabled")
      end
    end
  end

  describe "PATCH /admin/content_manager/events/:id/end_broadcast" do
    let(:event) { create(:event, manual_broadcast_end: true, broadcast_ended_at: nil) }

    context "when logged in as an admin" do
      include_context "with a signed-in super admin for events"

      it "updates broadcast_ended_at and enqueues the worker" do
        allow(Events::ManageBroadcastBillboardsWorker).to receive(:perform_async)

        patch end_broadcast_admin_event_path(event)

        expect(response).to redirect_to(admin_event_path(event))
        expect(flash[:notice]).to include("Broadcast manually ended")
        expect(event.reload.broadcast_ended_at).to be_within(1.second).of(Time.current)
        expect(Events::ManageBroadcastBillboardsWorker).to have_received(:perform_async)
      end
    end
  end

  describe "GET /admin/content_manager/events/new" do
    context "when logged in as an admin" do
      include_context "with a signed-in super admin for events"

      it "renders a blank new event form without scanning the organizations table" do
        create_list(:organization, 2)
        unbounded_org_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql].to_s
          unbounded_org_queries << sql if sql.include?('FROM "organizations"') && sql.exclude?("LIMIT")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get new_admin_event_path
        end

        expect(response).to have_http_status(:success)
        expect(unbounded_org_queries).to be_empty
        expect(response.body).to include('name="event[organization_id]"', 'type="number"')
      end

      it "pre-fills the form with attributes from the original event when fork_from_id is passed" do
        original_event = create(:event, title: "Original Event Title", description: "Original Description",
                                        full_details: "Original Full Details Dump",
                                        allow_articles: true,
                                        tag_list: %w[ruby rails])

        get new_admin_event_path(fork_from_id: original_event.id)

        expect(response).to have_http_status(:success)
        expect(response.body).to include("Original Event Title")
        expect(response.body).to include("Original Description")
        expect(response.body).to include("Original Full Details Dump")
        expect(response.body).to include("ruby, rails")
      end
    end
  end

  describe "GET /admin/content_manager/events/:id/fork" do
    let(:event) { create(:event) }

    context "when logged in as an admin" do
      include_context "with a signed-in super admin for events"

      it "redirects to the new event path with fork_from_id parameter" do
        get fork_admin_event_path(event)

        expect(response).to redirect_to(new_admin_event_path(fork_from_id: event.id))
      end
    end
  end

  describe "fine-grained Event sub-permissions" do
    def create_restricted_event_admin(*clauses)
      create(:user).tap do |u|
        u.add_role(:single_resource_admin, Event)
        SubPermissions.update_grant(
          user: u,
          resource_type: "Event",
          sub_permissions: SubPermissions.build(allow: clauses),
        )
      end
    end

    it "hides signups (without querying them), Delete, and End Broadcast when restricted admin lacks clauses",
       :aggregate_failures do
      restricted = create_restricted_event_admin
      login_as(restricted)
      attendee = create(:user, name: "Secret Attendee", username: "secretattendee")
      event = create(:event, published: true, manual_broadcast_end: true, broadcast_ended_at: nil)
      create(:event_signup, event: event, user: attendee)

      signup_queries = []
      callback = lambda do |*, payload|
        signup_queries << payload[:sql].to_s if payload[:sql].to_s.include?('FROM "event_signups"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_event_path(event)
      end

      expect(response).to have_http_status(:success)
      expect(signup_queries).to be_empty
      expect(response.body).not_to include("Secret Attendee", "@secretattendee", "End Broadcast")
      expect(response.body).not_to include('href="#event-signups"')

      get admin_events_path
      expect(response).to have_http_status(:success)
      expect(response.body).not_to include('data-method="delete"')
    end

    it "shows published sessions read-only but leaves draft hierarchy tools available", :aggregate_failures do
      login_as(create_restricted_event_admin)
      event = create(:event, published: true)
      create(:event_membership, parent_event: event, child_event: create(:event), role: "Workshop")

      get admin_event_path(event)
      hierarchy = Nokogiri::HTML(response.body).at_css("#event-hierarchy")
      expect(hierarchy.text).to include("Workshop")
      expect(hierarchy.css("form")).to be_empty

      event.update!(published: false)
      get admin_event_path(event)
      expect(Nokogiri::HTML(response.body).at_css("#event-hierarchy form")).to be_present
    end

    it "strips privileged flags on fork and enforces sub-permissions on create, update, destroy, and end_broadcast",
       :aggregate_failures do
      restricted = create_restricted_event_admin
      login_as(restricted)
      source = create(:event, published: true, elevated: true, priority_elevation: true,
                              broadcast_config: :global_broadcast, manual_broadcast_end: true)

      get new_admin_event_path(fork_from_id: source.id)
      expect(response).to have_http_status(:success)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("#event_published")["checked"]).to be_nil
      expect(doc.at_css("#event_elevated")["checked"]).to be_nil

      # Draft creation succeeds
      post admin_events_path, params: {
        event: {
          title: "Restricted Draft",
          event_name_slug: "restricted-draft",
          event_variation_slug: "v1",
          start_time: 1.day.from_now,
          end_time: 2.days.from_now,
          published: false
        }
      }
      expect(response).to redirect_to(admin_events_path)

      # Publishing blocked with 403
      post admin_events_path, params: {
        event: {
          title: "Forbidden Live",
          event_name_slug: "forbidden-live",
          event_variation_slug: "v1",
          start_time: 1.day.from_now,
          end_time: 2.days.from_now,
          published: true
        }
      }
      expect(response).to have_http_status(:forbidden)

      # Editing published event blocked, pure unpublish allowed
      patch admin_event_path(source), params: { event: { title: "Hijacked" } }
      expect(response).to have_http_status(:forbidden)
      expect(source.reload.title).not_to eq("Hijacked")

      patch admin_event_path(source), params: { event: { published: false } }
      expect(response).to redirect_to(admin_events_path)
      expect(source.reload.published).to be(false)

      # Destroy and end_broadcast blocked without delete / broadcast
      delete admin_event_path(source)
      expect(response).to have_http_status(:forbidden)
      expect(Event.exists?(source.id)).to be(true)

      patch end_broadcast_admin_event_path(source)
      expect(response).to have_http_status(:forbidden)
      expect(source.reload.broadcast_ended_at).to be_nil

      # Dedicated clauses unlock delete and end_broadcast
      login_as(create_restricted_event_admin("broadcast", "delete"))
      allow(Events::ManageBroadcastBillboardsWorker).to receive(:perform_async)
      patch end_broadcast_admin_event_path(source)
      expect(response).to redirect_to(admin_event_path(source))
      expect(source.reload.broadcast_ended_at).to be_present

      delete admin_event_path(source)
      expect(response).to redirect_to(admin_events_path)
      expect(Event.exists?(source.id)).to be(false)
    end
  end
end
