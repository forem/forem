require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Organization Pages Controller Backend Protection" do
  before_all { RequestStore.clear! }

  let_it_be(:organization, refind: true) { create(:organization) }
  let_it_be(:admin_user, refind: true) do
    create(:user, :without_profile, profile_image: nil).tap do |user|
      create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
    end
  end

  before do
    sign_in admin_user
  end

  after do
    FeatureFlag.disable(:org_readme, FeatureFlag::Actor[organization])
  end

  describe "GET /:slug/settings/pages" do
    it "returns 404 when feature flag is disabled and 200 when enabled", :aggregate_failures do
      FeatureFlag.disable(:org_readme)
      expect do
        get organization_pages_path(organization.slug)
      end.to raise_error(ActiveRecord::RecordNotFound)

      FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
      get organization_pages_path(organization.slug)
      expect(response).to have_http_status(:success)
    end
  end

  describe "POST /:slug/settings/pages" do
    before { FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization]) }

    context "when creating the first page" do
      it "rejects invalid first-page submissions and creates the readme Showcase page", :aggregate_failures do
        post organization_pages_path(organization.slug), params: {
          page: { title: "Welcome", body_markdown: "# Welcome", show_in_navigation: false }
        }
        expect(response).to have_http_status(:unprocessable_entity)
        expect(organization.pages).to be_empty
        expect(Nokogiri::HTML(response.body).at_css("#page_show_in_navigation")).to be_nil

        other_form = create(:organization_lead_form)
        expect do
          post organization_pages_path(organization.slug), params: {
            page: {
              title: "Welcome",
              body_markdown: "{% org_lead_form #{other_form.id} %}"
            }
          }
        end.not_to change(Page, :count)
        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.body).to include(I18n.t("liquid_tags.org_lead_form_tag.wrong_organization"))

        expect do
          post organization_pages_path(organization.slug), params: {
            page: { title: "Welcome", body_markdown: "# Hello showcase" }
          }
        end.to change(Page, :count).by(1)

        page = organization.pages.last
        expect(page.slug).to eq("#{organization.slug}/readme")
        expect(page.title).to eq("Welcome")
      end

      it "defaults a blank first-page title to Showcase", :aggregate_failures do
        post organization_pages_path(organization.slug), params: {
          page: { title: " ", body_markdown: "# Hello showcase" }
        }

        expect(response).to redirect_to(organization_pages_path(organization.slug))
        expect(organization.main_page.title).to eq(I18n.t("views.organizations.showcase"))
      end
    end

    context "when creating subsequent pages" do
      before do
        # Create first page
        create(:page, organization: organization, slug: "#{organization.slug}/readme", template: "full_within_layout")
      end

      it "rejects invalid slug suffixes and creates a custom page with a valid slug suffix", :aggregate_failures do
        expect do
          post organization_pages_path(organization.slug), params: {
            page: { title: "About Us", body_markdown: "# Custom about page", slug_suffix: "!!!" }
          }
        end.not_to change(Page, :count)
        expect(response).to have_http_status(:unprocessable_entity)

        expect do
          post organization_pages_path(organization.slug), params: {
            page: { title: "About Us", body_markdown: "# Custom about page", slug_suffix: "about" }
          }
        end.to change(Page, :count).by(1)

        page = organization.pages.last
        expect(page.slug).to eq("#{organization.slug}/about")
      end
    end
  end

  describe "PATCH /:slug/settings/pages/:id" do
    before { FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization]) }

    let_it_be(:readme_page, refind: true) do
      create(:page, organization: organization, slug: "#{organization.slug}/readme", template: "full_within_layout")
    end
    let_it_be(:custom_page, refind: true) do
      create(:page, organization: organization, slug: "#{organization.slug}/about", template: "full_within_layout")
    end

    it "manages visibility toggling, Showcase protection, and hidden page indicators", :aggregate_failures do
      patch update_organization_page_path(organization.slug, readme_page), params: {
        page: { show_in_navigation: false }
      }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(readme_page.reload.show_in_navigation?).to be(true)
      expect(response.body).to include(I18n.t("models.page.navigation_showcase_required"))
      expect(Nokogiri::HTML(response.body).at_css("#page_show_in_navigation")).to be_nil

      patch update_organization_page_path(organization.slug, custom_page), params: {
        page: { slug_suffix: "about", show_in_navigation: false }
      }
      expect(response).to redirect_to(organization_pages_path(organization.slug))
      expect(custom_page.reload).to have_attributes(show_in_navigation: false, position: 0)

      get edit_organization_page_path(organization.slug, custom_page)
      checkbox = Nokogiri::HTML(response.body).at_css("#page_show_in_navigation")
      expect(checkbox).to be_present
      expect(checkbox["checked"]).to be_nil
      expect(response.body).to include(I18n.t("views.organization_settings.pages.navigation_hint"))

      get organization_pages_path(organization.slug)
      expect(response.body).to include(I18n.t("views.organization_settings.pages.hidden_from_tabs"))

      get organization_settings_path(organization.slug)
      expect(response).to have_http_status(:ok)
      summary = Nokogiri::HTML(response.body).at_css("#section-pages-list")
      expect(summary.text).to include(I18n.t("views.organization_settings.pages.hidden_from_tabs"))

      patch update_organization_page_path(organization.slug, custom_page), params: {
        page: { slug_suffix: "about", show_in_navigation: true }
      }
      expect(response).to redirect_to(organization_pages_path(organization.slug))
      expect(custom_page.reload).to have_attributes(show_in_navigation: true, position: 0)
    end

    it "handles non-Showcase /readme slugs and hidden-page promotion to Showcase", :aggregate_failures do
      readme_page.update!(slug: "#{organization.slug}/home")
      custom_page.update!(slug: "#{organization.slug}/readme", position: 1, show_in_navigation: false)

      get edit_organization_page_path(organization.slug, custom_page)
      expect(Nokogiri::HTML(response.body).at_css("#page_show_in_navigation")).to be_present

      readme_page.destroy!

      get organization_pages_path(organization.slug)
      expect(response.body).not_to include(I18n.t("views.organization_settings.pages.hidden_from_tabs"))

      get organization_settings_path(organization.slug)
      summary = Nokogiri::HTML(response.body).at_css("#section-pages-list")
      expect(summary.text).not_to include(I18n.t("views.organization_settings.pages.hidden_from_tabs"))
    end

    it "updates details, prevents readme slug change, enqueues cache bust, and rejects invalid slug suffixes",
       :aggregate_failures do
      sidekiq_assert_enqueued_with(job: Pages::BustCacheWorker, args: [readme_page.slug, organization.id]) do
        patch update_organization_page_path(organization.slug, readme_page), params: {
          page: { title: "Updated Showcase Title", slug_suffix: "something-else" }
        }
      end
      expect(readme_page.reload.title).to eq("Updated Showcase Title")
      expect(readme_page.slug).to eq("#{organization.slug}/readme")

      patch update_organization_page_path(organization.slug, custom_page), params: {
        page: { title: "New Title", slug_suffix: "!!!" }
      }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(custom_page.reload.title).not_to eq("New Title")
    end
  end

  describe "DELETE /:slug/settings/pages/:id" do
    before { FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization]) }

    let!(:readme_page) do
      create(:page, organization: organization, slug: "#{organization.slug}/readme", template: "full_within_layout")
    end

    it "deletes the page" do
      expect do
        delete organization_page_path(organization.slug, readme_page)
      end.to change(Page, :count).by(-1)
    end
  end

  describe "PATCH /:slug/settings/pages/:id/reorder" do
    before { FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization]) }

    let!(:readme_page) do
      create(:page, organization: organization, slug: "#{organization.slug}/showcase",
                    template: "full_within_layout")
    end
    let!(:first_page) do
      create(:page, organization: organization, slug: "#{organization.slug}/first",
                    template: "full_within_layout")
    end
    let!(:second_page) do
      create(:page, organization: organization, slug: "#{organization.slug}/second",
                    template: "full_within_layout")
    end

    it "validates direction, keeps Showcase pinned first, and reorders custom pages", :aggregate_failures do
      patch reorder_organization_page_path(organization.slug, second_page), params: { direction: "sideways" }
      expect(response).to have_http_status(:unprocessable_entity)

      patch reorder_organization_page_path(organization.slug, readme_page), params: { direction: "down" }
      expect(response).to redirect_to(organization_pages_path(organization.slug))
      expect(organization.ordered_pages.first).to eq(readme_page)

      sidekiq_assert_enqueued_with(job: Pages::BustCacheWorker, args: [second_page.slug, organization.id]) do
        patch reorder_organization_page_path(organization.slug, second_page), params: { direction: "up" }
      end
      expect(response).to redirect_to(organization_pages_path(organization.slug))
      expect(organization.ordered_pages.ids).to eq([readme_page.id, second_page.id, first_page.id])
    end

    it "keeps the promoted Showcase pinned after deleting earlier pages", :aggregate_failures do
      first_page.update_column(:position, 1)
      second_page.update_column(:position, 2)
      third_page = create(:page, organization: organization, slug: "#{organization.slug}/third",
                                 template: "full_within_layout", position: 3)
      fourth_page = create(:page, organization: organization, slug: "#{organization.slug}/fourth",
                                  template: "full_within_layout", position: 4)

      delete organization_page_path(organization.slug, readme_page)
      expect(response).to redirect_to(organization_pages_path(organization.slug))
      delete organization_page_path(organization.slug, first_page)
      expect(response).to redirect_to(organization_pages_path(organization.slug))
      expect(organization.main_page).to eq(second_page)

      patch reorder_organization_page_path(organization.slug, fourth_page), params: { direction: "up" }

      expect(response).to redirect_to(organization_pages_path(organization.slug))
      expect(organization.main_page).to eq(second_page)
      expect(organization.ordered_pages.ids).to eq([second_page.id, fourth_page.id, third_page.id])
      expect(organization.ordered_pages.pluck(:position)).to eq([0, 1, 2])
    end
  end

  describe "POST /:slug/settings/pages/preview" do
    before { FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization]) }

    it "renders the markdown preview" do
      post organization_pages_preview_path(organization.slug), params: { body_markdown: "**bold text**" }
      expect(response).to have_http_status(:success)
      expect(response.parsed_body["processed_html"]).to include("<strong>bold text</strong>")
    end
  end

  describe "Sandboxed Embedded HTML Pages management" do
    before { FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization]) }

    it "renders the sandboxed HTML editor and preview endpoint for embed pages", :aggregate_failures do
      get new_organization_page_path(organization.slug, kind: "embed")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('id="org-embed-html-editor"')
      expect(response.body).to include("sandbox=\"#{OrganizationEmbedsController::SANDBOX_DIRECTIVE}\"")
      expect(response.body).not_to include("allow-same-origin")

      post organization_pages_preview_path(organization.slug),
           params: { body_html: '<iframe srcdoc="bad"></iframe><div id="org-p">OK</div>' }
      expect(response).to have_http_status(:ok)
      wrapped = response.parsed_body.fetch("wrapped_html")
      expect(wrapped).to include('<div id="org-p">OK</div>')
      expect(wrapped).to include('data-forem-wrapper-script="1"')
      expect(wrapped).not_to include('srcdoc="bad"')
    end

    it "keeps the editor scoped to organization embeds and uses the existing update path", :aggregate_failures do
      create(:page, organization: organization, slug: "#{organization.slug}/readme")
      post organization_pages_path(organization.slug), as: :json, params: {
        page: { template: "embed_html", title: "Calculator", slug_suffix: "calc", body_html: "<p>Sum</p>" }
      }
      page = organization.ordered_embed_pages.last
      expect(response.parsed_body["update_path"]).to eq(update_organization_page_path(organization.slug, page))

      get edit_organization_page_path(organization.slug, page)
      html = Nokogiri::HTML(response.body)
      expect(html.css("#files a").pluck("href")).to eq([edit_organization_page_path(organization.slug, page)])
      preview = html.at_css("#org-embed-html-editor")["data-preview-url"]
      expect(preview).to eq(organization_pages_preview_path(organization.slug))

      patch update_organization_page_path(organization.slug, page), as: :json, params: {
        page: { slug_suffix: "calc", description: "" }
      }
      expect(response.parsed_body["description"]).to eq(organization.summary.presence || organization.name)
    end

    it "creates an embed_html page without hijacking Showcase and renders it in a separate section",
       :aggregate_failures do
      expect do
        post organization_pages_path(organization.slug), params: {
          page: {
            template: "embed_html",
            title: "Pricing Widget",
            slug_suffix: "pricing-widget",
            body_html: "<div id='pricing'><script>window.x = 1;</script></div>"
          }
        }
      end.to change(Page, :count).by(1)

      embed_page = organization.ordered_embed_pages.last
      expect(embed_page.slug).to eq("#{organization.slug}/embed/pricing-widget")
      expect(embed_page.template).to eq("embed_html")
      expect(embed_page.body_markdown).to be_nil
      expect(organization.main_page).to be_nil

      # Creating the first Markdown page afterwards still creates the Showcase /readme page
      post organization_pages_path(organization.slug), params: {
        page: { title: "Welcome Showcase", body_markdown: "# Hello" }
      }
      expect(organization.reload.main_page.slug).to eq("#{organization.slug}/readme")

      get organization_pages_path(organization.slug)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('id="section-markdown-pages"')
      expect(response.body).to include('id="section-embed-pages"')
      expect(response.body).to include("Pricing Widget")
      expect(response.body).to include("{% embed #{URL.url("/#{organization.slug}/embed/pricing-widget")} %}")
      expect(organization.ordered_pages).not_to include(embed_page)
      expect(organization.ordered_embed_pages).to eq([embed_page])
    end

    it "updates and deletes an embed_html page and ignores reorder requests", :aggregate_failures do
      embed_page = create(
        :page,
        organization: organization,
        title: "Old Widget",
        slug: "#{organization.slug}/embed/old-widget",
        template: "embed_html",
        body_markdown: nil,
        body_html: "<p>Old</p>",
      )

      expected_args = ["#{organization.slug}/embed/new-widget", organization.id]
      sidekiq_assert_enqueued_with(job: Pages::BustCacheWorker, args: expected_args) do
        patch update_organization_page_path(organization.slug, embed_page), params: {
          page: {
            title: "New Widget",
            slug_suffix: "new-widget",
            body_html: "<p>Updated</p>"
          }
        }
      end

      expect(embed_page.reload.title).to eq("New Widget")
      expect(embed_page.slug).to eq("#{organization.slug}/embed/new-widget")
      expect(embed_page.body_html).to eq("<p>Updated</p>")

      patch reorder_organization_page_path(organization.slug, embed_page), params: { direction: "up" }
      expect(response).to redirect_to(organization_pages_path(organization.slug))

      expect do
        delete organization_page_path(organization.slug, embed_page)
      end.to change(Page, :count).by(-1)
    end

    it "forbids suspended and limited org admins and enforces embed creation, update, and preview rate limits",
       :aggregate_failures do
      limiter = instance_double(RateLimitChecker)
      allow(admin_user).to receive(:rate_limiter).and_return(limiter)
      allow(limiter).to receive(:consume!).with(:embed_page_creation)
        .and_raise(RateLimitChecker::LimitReached.new(60))
      allow(limiter).to receive(:consume!).with(:embed_page_preview)
        .and_raise(RateLimitChecker::LimitReached.new(60))

      post organization_pages_path(organization.slug), params: {
        page: { template: "embed_html", title: "Capped", slug_suffix: "capped", body_html: "<p>Hi</p>" }
      }
      expect(response).to have_http_status(:unprocessable_entity)

      post organization_pages_preview_path(organization.slug), params: { body_html: "<p>Preview</p>" }
      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body["error"]).to be_present

      admin_user.add_role(:limited)
      expect do
        get new_organization_page_path(organization.slug, kind: "embed")
      end.to raise_error(Pundit::NotAuthorizedError)
      expect do
        post organization_pages_preview_path(organization.slug), params: { body_html: "<p>Preview</p>" }
      end.to raise_error(Pundit::NotAuthorizedError)

      admin_user.remove_role(:limited)
      admin_user.add_role(:suspended)
      expect do
        get organization_pages_path(organization.slug)
      end.to raise_error(Pundit::NotAuthorizedError)
    end
  end
end
