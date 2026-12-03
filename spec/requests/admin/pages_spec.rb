require "rails_helper"
require "requests/shared_examples/internal_policy_dependant_request"

RSpec.describe "/admin/customization/pages" do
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
      sign_in create(:user, :admin)
      get new_admin_page_path
      expect(response.body).not_to include("Feature Flag")
    end

    it "prefills the page when page param is passed to new" do
      page = create(:page)
      sign_in create(:user, :admin)
      get new_admin_page_path, params: { page: page.id }
      expect(response.body).to include(" (Forking <code style='margin-left: 8px;'>#{page.slug}</code>)")
    end
  end

  describe "removing the social image" do
    let(:admin) { create(:user, :super_admin) }
    let(:page_record) do
      create(:page, social_image: fixture_file_upload("800x600.png", "image/png"))
    end

    before { sign_in admin }

    it "offers the remove checkbox only when an image is stored" do
      get edit_admin_page_path(page_record)
      expect(response.body).to include("page[remove_social_image]")

      get edit_admin_page_path(create(:page))
      expect(response.body).not_to include("page[remove_social_image]")
    end

    it "clears the stored image" do
      expect(page_record.social_image).to be_present

      patch admin_page_path(page_record), params: { page: { remove_social_image: "1" } }

      expect(page_record.reload.social_image).not_to be_present
    end

    it "keeps the image when the flag is not set" do
      patch admin_page_path(page_record), params: { page: { title: "New title", remove_social_image: "0" } }

      expect(page_record.reload.social_image).to be_present
    end

    it "stores a replacement upload even when the remove flag is sent too" do
      patch admin_page_path(page_record), params: {
        page: { social_image: fixture_file_upload("800x600.jpg", "image/jpeg"), remove_social_image: "1" }
      }

      expect(page_record.reload.social_image).to be_present
    end
  end

  describe "mass assignment security" do
    let(:admin) { create(:user, :super_admin) }
    let(:organization) { create(:organization) }

    before { sign_in admin }

    it "filters out organization_id on create" do
      expect {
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
      }.to change(Page, :count).by(1)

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
end
