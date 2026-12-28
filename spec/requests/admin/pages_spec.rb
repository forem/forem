require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"
require "requests/shared_examples/internal_policy_dependant_request"

RSpec.describe "/admin/customization/pages" do
  before_all { RequestStore.clear! }

  def create(name, *traits, **options)
    return super(:user, *([:without_profile] | traits), profile_image: nil, **options) if name == :user

    super
  end

  let_it_be(:admin, refind: true) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:super_admin, refind: true) { create(:user, :super_admin, :without_profile, profile_image: nil) }

  it_behaves_like "an InternalPolicy dependant request", Page do
    let(:request) { get admin_pages_path }
  end

  describe "when managing feature flags" do
    it "allows tech admins to manage the feature flag for a page" do
      user = create(:user, :admin, :tech_admin)
      sign_in user
      get new_admin_page_path
      expect(response.body).to include("Feature Flag")
    end

    it "does not allow non tech admins to manage the feature flag for a page" do
      sign_in admin
      get new_admin_page_path
      expect(response.body).not_to include("Feature Flag")
    end

    it "prefills the page when page param is passed to new" do
      page = create(:page)
      sign_in admin
      get new_admin_page_path, params: { page: page.id }
      expect(response.body).to include(" (Forking <code style='margin-left: 8px;'>#{page.slug}</code>)")
    end

    it "prevents forking embed_html pages and hides their Fork button", :aggregate_failures do
      owner = create(:user, username: "embedforkuser")
      embed_page = create(:page, user: owner, title: "Sandboxed Widget", body_html: "<script>alert(1)</script>")
      sign_in admin

      get admin_pages_path
      expect(response.body).not_to include(new_admin_page_path(page: embed_page.id))

      get new_admin_page_path, params: { page: embed_page.id }
      expect(response).to redirect_to(admin_pages_path)
      expect(flash[:error]).to eq(I18n.t("admin.pages_controller.cannot_fork_embed_html"))
    end
  end

  describe "removing the social image" do
    let(:page_record) do
      create(:page, social_image: fixture_file_upload("800x600.png", "image/png"))
    end

    before { sign_in super_admin }

    it "shows the remove checkbox only when stored, keeps or replaces on update, and clears when flagged",
       :aggregate_failures do
      get edit_admin_page_path(page_record)
      expect(response.body).to include("page[remove_social_image]")

      get edit_admin_page_path(create(:page))
      expect(response.body).not_to include("page[remove_social_image]")

      patch admin_page_path(page_record), params: { page: { title: "New title", remove_social_image: "0" } }
      expect(page_record.reload.social_image).to be_present

      patch admin_page_path(page_record), params: {
        page: { social_image: fixture_file_upload("800x600.jpg", "image/jpeg"), remove_social_image: "1" }
      }
      expect(page_record.reload.social_image.filename).to end_with(".jpg")

      patch admin_page_path(page_record), params: { page: { remove_social_image: "1" } }
      expect(page_record.reload.social_image).not_to be_present
    end
  end

  describe "mass assignment security" do
    let_it_be(:organization) { create(:organization) }

    before { sign_in super_admin }

    it "filters out organization_id on create" do
      expect do
        post admin_pages_path, params: {
          page: {
            title: "Test Spoof",
            description: "A page",
            slug: "test-spoof",
            template: "contained",
            body_markdown: "hello",
            organization_id: organization.id
          }
        }
      end.to change(Page, :count).by(1)

      expect(Page.last.organization_id).to be_nil
    end

    it "filters out organization_id on update" do
      page_record = create(:page)
      patch admin_page_path(page_record), params: {
        page: { organization_id: organization.id }
      }
      expect(page_record.reload.organization_id).to be_nil
    end
  end

  describe "GET /admin/customization/pages" do
    before_all { RequestStore.clear! }

    let_it_be(:page_template) { create(:page_template, name: "Launch Layout") }
    let_it_be(:organization) { create(:organization, name: "Acme Org") }
    let_it_be(:owner) { create(:user, :without_profile, profile_image: nil, username: "embedowner") }
    let_it_be(:event) do
      create(:event, title: "Forem Conf", event_name_slug: "forem-conf", event_variation_slug: "2026")
    end

    before_all do
      create(:page, title: "Org Page", slug: "org-page", organization: organization, page_template: page_template,
                    template_data: { "title" => "Org Page" }, body_html: "<p>Heavy body</p>")
      create(:page, title: "User Embed", user: owner, body_html: "<p>Widget</p>")
      create(:page, title: "Event Page", slug: "events/forem-conf/2026/schedule", event: event,
                    body_markdown: "Event markdown")
    end

    before do
      sign_in super_admin
      stub_const("Admin::PagesController::PER_PAGE", 2)
    end

    it "avoids COUNT(*), trims heavy columns, coalesces metadata queries, and paginates with association metadata",
       :aggregate_failures do
      queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA" || payload[:cached]

        queries << payload[:sql]
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get admin_pages_path
      end

      expect(response).to have_http_status(:ok)
      expect(queries.grep(/SELECT COUNT\(\*\) FROM "pages"/i)).to be_empty
      expect(queries.grep(/SELECT "pages"\.\* FROM "pages"/i)).to be_empty
      expect(queries.grep(/FROM "pages" WHERE "pages"\."slug" IN/i).size).to eq(1)
      expect(queries.grep(/SELECT 1 AS one FROM "page_templates"/i)).to be_empty
      expect(queries.grep(/SELECT COUNT\(\*\) FROM "page_templates"/i).size).to eq(1)

      doc = Nokogiri::HTML(response.body)
      expect(doc.css('[data-testid="page"]').size).to eq(2)
      expect(response.body).to include("Event Page", "User Embed", "Event: Forem Conf", "User: @embedowner",
                                       "/events/forem-conf/2026/p/schedule", "You have 1 page template(s) available.")
      expect(doc.at_css('nav.admin-pagination a[rel="next"]')).to be_present

      get admin_pages_path, params: { page: 2 }

      page_two_doc = Nokogiri::HTML(response.body)
      expect(page_two_doc.css('[data-testid="page"]').size).to eq(1)
      expect(response.body).to include("Org Page", "Org: Acme Org", "Launch Layout")
      expect(page_two_doc.at_css('nav.admin-pagination a[rel="prev"]')).to be_present
      expect(page_two_doc.at_css('nav.admin-pagination a[rel="next"]')).to be_nil
    end

    it "renders a previous-page link on empty pages and normalizes malformed or out-of-range page params" do
      get admin_pages_path, params: { page: 3 }
      empty_doc = Nokogiri::HTML(response.body)
      expect(response).to have_http_status(:ok)
      expect(empty_doc.css('[data-testid="page"]')).to be_empty
      expect(empty_doc.at_css('nav.admin-pagination a[rel="prev"]')&.attr("href")).to eq(admin_pages_path(page: 2))
      expect(empty_doc.at_css('nav.admin-pagination a[rel="next"]')).to be_nil

      ["abc", -5, %w[2], { nested: "2" }].each do |malformed|
        get admin_pages_path, params: { page: malformed }
        expect(response).to have_http_status(:ok)
        expect(Nokogiri::HTML(response.body).css('[data-testid="page"]').size).to eq(2)
      end

      get admin_pages_path, params: { page: 999_999_999 }
      clamped_doc = Nokogiri::HTML(response.body)
      expect(response).to have_http_status(:ok)
      expect(clamped_doc.at_css('nav.admin-pagination a[rel="prev"]')&.attr("href"))
        .to eq(admin_pages_path(page: Admin::PagesController::MAX_PAGE - 1))
    end

    it "hides the next-page link when current_page reaches MAX_PAGE" do
      stub_const("Admin::PagesController::MAX_PAGE", 1)
      get admin_pages_path, params: { page: 1 }

      capped_doc = Nokogiri::HTML(response.body)
      expect(response).to have_http_status(:ok)
      expect(capped_doc.at_css('nav.admin-pagination a[rel="next"]')).to be_nil
    end
  end
end
