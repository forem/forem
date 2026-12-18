require "rails_helper"
require "requests/shared_examples/event_super_admin"

RSpec.describe "Admin::EventPages" do
  let(:regular_user) { create(:user) }
  let(:event) do
    create(
      :event,
      title: "Forem Summit",
      event_name_slug: "forem-summit",
      event_variation_slug: "2026",
      type_of: :conference,
    )
  end

  describe "authorization" do
    it "denies access to regular users" do
      login_as(regular_user)
      expect { get admin_event_pages_path(event) }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "allows Event single_resource_admin users" do
      event_admin = create(:user)
      event_admin.add_role(:single_resource_admin, Event)
      login_as(event_admin)

      get admin_event_pages_path(event)
      expect(response).to have_http_status(:success)
    end
  end

  describe "CRUD, optional readme showcase, reordering, and preview" do
    include_context "with a signed-in super admin for events"

    it "lists markdown pages and embed_html pages on index" do
      create(:page, event: event, slug: event.page_slug_for("schedule"), title: "Schedule")
      create(
        :page,
        event: event,
        slug: event.embed_page_slug_for("widget"),
        title: "Schedule Widget",
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<div>Widget</div>",
      )

      get admin_event_pages_path(event)

      expect(response).to have_http_status(:success)
      expect(response.body).to include("Schedule", "Schedule Widget", event.embed_page_slug_for("widget"))
      expect(response.body).to include(I18n.t("views.admin.event_pages.new_showcase"))
    end

    it "creates a top-level markdown page" do
      expect do
        post admin_event_pages_path(event), params: {
          page: {
            title: "Speakers",
            slug_suffix: "speakers",
            description: "Keynote speakers",
            body_markdown: "## Speakers"
          }
        }
      end.to change(Page, :count).by(1)

      created = event.pages.last
      expect(response).to redirect_to(admin_event_pages_path(event))
      expect(created.slug).to eq("events/forem-summit/2026/speakers")
      expect(created.event_showcase?).to be(false)
      expect(created.position).to eq(1)
    end

    it "creates an optional readme showcase page" do
      post admin_event_pages_path(event), params: {
        kind: "showcase",
        page: {
          title: "Welcome",
          body_markdown: "# Welcome to Summit"
        }
      }

      showcase_page = event.pages.order(:id).last
      expect(response).to redirect_to(admin_event_pages_path(event))
      expect(showcase_page.slug).to eq("events/forem-summit/2026/readme")
      expect(showcase_page.event_showcase?).to be(true)
      expect(showcase_page.position).to eq(0)
      expect(event.main_page).to eq(showcase_page)
    end

    it "keeps the readme slug pinned when editing a showcase page" do
      showcase = create(:page, event: event, slug: event.page_slug_for("readme"), title: "Showcase", position: 0)

      patch admin_event_page_path(event, showcase), params: {
        page: {
          title: "Updated Showcase",
          slug_suffix: "something-else",
          body_markdown: "# Updated Showcase"
        }
      }

      expect(response).to redirect_to(admin_event_pages_path(event))
      expect(showcase.reload).to have_attributes(
        title: "Updated Showcase",
        slug: "events/forem-summit/2026/readme",
        position: 0,
      )
    end

    it "creates and updates sandboxed embed_html pages" do
      expect do
        post admin_event_pages_path(event), params: {
          page: {
            template: Page::EMBED_HTML_TEMPLATE,
            title: "Agenda Widget",
            slug_suffix: "agenda-widget",
            body_html: "<div>Interactive Agenda</div>"
          }
        }
      end.to change(Page, :count).by(1)

      embed_page = event.pages.embed_html.last
      expect(embed_page.slug).to eq("events/forem-summit/2026/embed/agenda-widget")

      patch admin_event_page_path(event, embed_page), params: {
        page: {
          title: "Updated Widget",
          slug_suffix: "agenda-v2",
          body_html: "<div>Updated Agenda</div>"
        }
      }

      expect(response).to redirect_to(admin_event_pages_path(event))
      expect(embed_page.reload.slug).to eq("events/forem-summit/2026/embed/agenda-v2")
      expect(embed_page.body_html).to include("Updated Agenda")
    end

    it "edits only this event's embeds and returns the full event embed URL", :aggregate_failures do
      create(:page, event: event, slug: event.page_slug_for("schedule"))
      page = create(:page, event: event, template: "embed_html", body_markdown: nil,
                           slug: event.embed_page_slug_for("agenda"), body_html: "<p>Agenda</p>")
      get edit_admin_event_page_path(event, page)
      html = Nokogiri::HTML(response.body)
      expect(html.css("#files a").pluck("href")).to eq([edit_admin_event_page_path(event, page)])
      expect(html.at_css("#event-embed-html-editor")["data-preview-url"]).to eq(preview_admin_event_pages_path(event))

      patch admin_event_page_path(event, page), as: :json, params: { page: { slug_suffix: "updated" } }
      expect(response.parsed_body["embed_url"]).to eq(URL.url("/#{event.embed_page_slug_for('updated')}"))
      expect(response.parsed_body["edit_path"]).to eq(edit_admin_event_page_path(event, page))
    end

    it "rejects invalid slug suffixes on markdown and embed pages" do
      expect do
        post admin_event_pages_path(event), params: {
          page: { title: "Bad", slug_suffix: "!!!", body_markdown: "Body" }
        }
      end.not_to change(Page, :count)
      expect(response).to have_http_status(:unprocessable_entity)

      expect do
        post admin_event_pages_path(event), params: {
          page: { template: Page::EMBED_HTML_TEMPLATE, title: "Bad Embed", slug_suffix: "!!!", body_html: "<p>Hi</p>" }
        }
      end.not_to change(Page, :count)
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rebuilds ordinary page slugs against a concurrently renamed event and skips locking unchanged-slug updates" do
      stale_event = Event.find(event.id)
      allow(Event).to receive(:find).and_return(stale_event)
      allow(stale_event).to receive(:reload).and_wrap_original do |method, **kwargs|
        Event.where(id: event.id).update_all(event_name_slug: "renamed-conf")
        method.call(**kwargs)
      end

      post admin_event_pages_path(event), params: {
        page: { title: "Schedule", slug_suffix: "schedule", body_markdown: "## Schedule" }
      }

      expect(response).to redirect_to(admin_event_pages_path(event))
      expect(stale_event).to have_received(:reload).with(lock: "FOR SHARE")
      created = event.reload.pages.find_by!(title: "Schedule")
      expect(created.slug).to eq("events/renamed-conf/#{event.event_variation_slug}/schedule")

      allow(stale_event).to receive(:reload).and_call_original
      patch admin_event_page_path(event, created), params: {
        page: { title: "Updated Schedule", slug_suffix: "schedule", body_markdown: "## Updated" }
      }
      expect(response).to redirect_to(admin_event_pages_path(event))
      expect(stale_event).to have_received(:reload).with(lock: "FOR SHARE").once
    end

    it "reorders non-showcase markdown pages while keeping readme pinned first" do
      readme = create(:page, event: event, slug: event.page_slug_for("readme"), title: "Readme", position: 0)
      first = create(:page, event: event, slug: event.page_slug_for("first"), title: "First", position: 1)
      second = create(:page, event: event, slug: event.page_slug_for("second"), title: "Second", position: 2)

      patch reorder_admin_event_page_path(event, second), params: { direction: "up" }

      expect(response).to redirect_to(admin_event_pages_path(event))
      expect(event.ordered_pages.ids).to eq([readme.id, second.id, first.id])
    end

    it "previews markdown and sandboxed embed_html" do
      post preview_admin_event_pages_path(event), params: { body_markdown: "## Preview Title" }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["processed_html"]).to include("Preview Title")

      post preview_admin_event_pages_path(event), params: { body_html: "<p>Sandboxed Preview</p>" }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["wrapped_html"]).to include("Sandboxed Preview")
    end

    it "deletes an event page" do
      page = create(:page, event: event, slug: event.page_slug_for("temp"), title: "Temp")

      expect do
        delete admin_event_page_path(event, page)
      end.to change(Page, :count).by(-1)

      expect(response).to redirect_to(admin_event_pages_path(event))
    end
  end

  describe "fine-grained Event sub-permissions on event pages" do
    let(:restricted_admin) do
      create(:user).tap do |u|
        u.add_role(:single_resource_admin, Event)
        SubPermissions.update_grant(
          user: u,
          resource_type: "Event",
          sub_permissions: SubPermissions.build(allow: []),
        )
      end
    end

    it "allows draft markdown pages while blocking embed_html pages and published-event page mutations",
       :aggregate_failures do
      draft_event = create(:event, published: false, event_name_slug: "draft-conf", event_variation_slug: "2026")
      published_event = create(:event, published: true, event_name_slug: "live-conf", event_variation_slug: "2026")
      login_as(restricted_admin)

      # Draft markdown page allowed
      post admin_event_pages_path(draft_event), params: {
        page: { title: "Schedule", slug_suffix: "schedule", body_markdown: "## Schedule" }
      }
      expect(response).to redirect_to(admin_event_pages_path(draft_event))

      # Draft embed_html blocked without manage_embed_pages
      get new_admin_event_page_path(draft_event, kind: "embed")
      expect(response).to have_http_status(:forbidden)

      post admin_event_pages_path(draft_event), params: {
        page: { template: Page::EMBED_HTML_TEMPLATE, title: "Widget", slug_suffix: "widget", body_html: "<p>Hi</p>" }
      }
      expect(response).to have_http_status(:forbidden)

      post preview_admin_event_pages_path(draft_event), params: { body_html: "<p>Hi</p>" }
      expect(response).to have_http_status(:forbidden)

      # Published event markdown page blocked without publish
      post admin_event_pages_path(published_event), params: {
        page: { title: "Rules", slug_suffix: "rules", body_markdown: "## Rules" }
      }
      expect(response).to have_http_status(:forbidden)

      # Grant manage_embed_pages -> draft embed succeeds
      SubPermissions.update_grant(
        user: restricted_admin,
        resource_type: "Event",
        sub_permissions: SubPermissions.build(allow: %w[manage_embed_pages]),
      )
      post admin_event_pages_path(draft_event), params: {
        page: { template: Page::EMBED_HTML_TEMPLATE, title: "Widget", slug_suffix: "widget", body_html: "<p>Hi</p>" }
      }
      expect(response).to redirect_to(admin_event_pages_path(draft_event))
    end
  end
end
