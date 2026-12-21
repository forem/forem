require "rails_helper"

RSpec.describe "Dashboard series" do
  let(:user) { create(:user) }

  it "requires a signed-in user to view or delete series", :aggregate_failures do
    collection = create(:collection, user: user)

    get dashboard_series_path
    expect(response).to redirect_to("/magic_links/new")

    expect { delete dashboard_series_collection_path(collection) }.not_to change(Collection, :count)
    expect(response).to redirect_to("/magic_links/new")
  end

  context "when signed in" do
    before { sign_in user }

    it "lists personal series and only offers to delete empty ones", :aggregate_failures do
      empty = create(:collection, user: user, slug: "empty-personal-series")
      draft_only = create(:collection, user: user, slug: "draft-only-series")
      create(:article, user: user, with_collection: draft_only, published: false)
      org_series = create(:collection, user: user, organization: create(:organization), slug: "org-series")
      other_series = create(:collection, slug: "someone-elses-series")

      get dashboard_series_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.body).to include(empty.slug, draft_only.slug)
      expect(response.body).not_to include(org_series.slug, other_series.slug)
      html = Nokogiri::HTML(response.body)
      expect(html.at_css(".js-series-link[aria-current='page']")["href"]).to eq(dashboard_series_path)
      forms = html.css("#user-dashboard details form")
      expect(forms.pluck("action")).to eq([dashboard_series_collection_path(empty)])
    end

    it "paginates without carrying over InstantClick's internal navigation flag", :aggregate_failures do
      stub_const("DashboardSeriesController::COLLECTIONS_PER_PAGE", 2)
      create_list(:collection, 3, user: user)

      get dashboard_series_path, params: { i: "i" }

      html = Nokogiri::HTML(response.body)
      next_link = html.at_css("nav.pagination a[rel='next']")
      expect(next_link["href"]).to eq("#{dashboard_series_path}?page=2")
      expect(html.css("#user-dashboard li").size).to eq(2)
    end

    it "falls back to the first page for non-scalar page parameters", :aggregate_failures do
      collection = create(:collection, user: user)

      get dashboard_series_path, params: { page: ["2"] }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(collection.slug)
    end

    it "deletes an empty personal series", :aggregate_failures do
      collection = create(:collection, user: user)

      expect { delete dashboard_series_collection_path(collection) }.to change(Collection, :count).by(-1)
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(dashboard_series_path)
      follow_redirect!
      expect(response.body).to include("Series deleted.")
    end

    it "does not delete a series that contains a draft", :aggregate_failures do
      collection = create(:collection, user: user)
      draft = create(:article, published: false, user: user, with_collection: collection)

      expect { delete dashboard_series_collection_path(collection) }.not_to change(Collection, :count)
      expect(response).to redirect_to(dashboard_series_path)
      expect(draft.reload.collection_id).to eq(collection.id)
      follow_redirect!
      expect(response.body).to include("This series still has posts")
    end

    it "does not delete another user's series", :aggregate_failures do
      collection = create(:collection)

      expect { delete dashboard_series_collection_path(collection) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(collection.reload).to be_persisted
    end

    it "does not delete shared organization series", :aggregate_failures do
      organization = create(:organization)
      create(:organization_membership, user: user, organization: organization, type_of_user: :admin)
      collection = create(:collection, user: user, organization: organization)

      expect { delete dashboard_series_collection_path(collection) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(collection.reload).to be_persisted
    end
  end
end
