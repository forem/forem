require "rails_helper"

RSpec.describe "Dashboard series" do
  let_it_be(:user) { create(:user) }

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

    it "shows status breakdowns, counts NULL published/published_at as draft, and links visible series",
       :aggregate_failures do
      mixed = create(:collection, user: user, slug: "rust-compiler")
      create(:article, :past, user: user, with_collection: mixed, past_published_at: 2.days.ago)
      create(:article, user: user, with_collection: mixed, published: true, published_at: 2.days.from_now)
      create(:article, user: user, with_collection: mixed, published: false)
      draft_only = create(:collection, user: user, slug: "draft-notes")
      create(:article, user: user, with_collection: draft_only, published: false)
      null_draft = create(:collection, user: user, slug: "unset-status-notes")
      create(:article, user: user, with_collection: null_draft, published: false).update_column(:published, nil)
      undated_draft = create(:collection, user: user, slug: "undated-future-notes")
      undated_article = create(:article, user: user, with_collection: undated_draft,
                                         published: true, published_at: 8.years.from_now)
      expect(undated_article.published).to be(true)
      expect(undated_article.published_at).to be_nil

      get dashboard_series_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      items = Nokogiri::HTML(response.body).css("#user-dashboard li").index_by { |li| li.at_css("h3").text.strip }
      expect(items[mixed.slug].at_css("h3 a")["href"]).to eq("#{user_series_path(user.username)}/#{mixed.id}")
      expect(items[mixed.slug].text).to include("1 published", "1 draft", "1 scheduled")
      [draft_only, null_draft, undated_draft].each do |series|
        expect(items[series.slug].at_css("h3 a")).to be_nil
        expect(items[series.slug].text).to include("1 draft")
        expect(items[series.slug].text).not_to include("published", "scheduled")
      end

      get dashboard_series_path, params: { filter: "draft" }
      expect(Nokogiri::HTML(response.body).css("#user-dashboard li h3").map { |h| h.text.strip })
        .to contain_exactly(mixed.slug, draft_only.slug, null_draft.slug, undated_draft.slug)

      get dashboard_series_path, params: { filter: "published" }
      expect(Nokogiri::HTML(response.body).css("#user-dashboard li h3").map { |h| h.text.strip })
        .to contain_exactly(mixed.slug)
    end

    it "only links series with published posts visible in the current subforem", :aggregate_failures do
      default_subforem = create(:subforem, domain: "default.test")
      other_subforem = create(:subforem, domain: "other.test")
      local_series = create(:collection, user: user, slug: "local-series")
      create(:article, :past, user: user, with_collection: local_series, subforem: default_subforem,
                              past_published_at: 1.day.ago)
      remote_series = create(:collection, user: user, slug: "remote-series")
      create(:article, :past, user: user, with_collection: remote_series, subforem: other_subforem,
                              past_published_at: 1.day.ago)

      get dashboard_series_path, headers: { "Host" => default_subforem.domain }
      items = Nokogiri::HTML(response.body).css("#user-dashboard li").index_by { |li| li.at_css("h3").text.strip }
      expect(items[local_series.slug].at_css("h3 a")["href"])
        .to eq("#{user_series_path(user.username)}/#{local_series.id}")
      expect(items[remote_series.slug].at_css("h3 a")).to be_nil
      expect(items[remote_series.slug].text).to include("1 published")
      expect(items[remote_series.slug].at_css("details form")).to be_nil

      get dashboard_series_path, headers: { "Host" => other_subforem.domain }
      items = Nokogiri::HTML(response.body).css("#user-dashboard li").index_by { |li| li.at_css("h3").text.strip }
      expect(items[remote_series.slug].at_css("h3 a")["href"])
        .to eq("#{user_series_path(user.username)}/#{remote_series.id}")
      expect(items[local_series.slug].at_css("h3 a")).to be_nil
    end

    it "filters by status, searches with escaped wildcards, sorts, and drops incompatible sorts", :aggregate_failures do
      published_series = create(:collection, user: user, slug: "beta-ruby-guide")
      create_list(:article, 2, :past, user: user, with_collection: published_series, past_published_at: 1.day.ago)
      draft_series = create(:collection, user: user, slug: "alpha-notes")
      create(:article, user: user, with_collection: draft_series, published: false)
      empty_series = create(:collection, user: user, slug: "gamma-empty")

      get dashboard_series_path, params: { sort: "posts-desc" }
      html = Nokogiri::HTML(response.body)
      expect(html.css("#user-dashboard li h3").map { |h| h.text.strip }).to eq(
        [published_series.slug, draft_series.slug, empty_series.slug],
      )
      tabs = html.css("[data-testid='dashboard-series-status-tabs'] a")
      expect(tabs.detect { |a| a.text == "Empty" }["href"]).to eq(dashboard_series_path(filter: "empty"))

      get dashboard_series_path, params: { sort: "name-asc" }
      html = Nokogiri::HTML(response.body)
      expect(html.css("#user-dashboard li h3").map { |h| h.text.strip }).to eq(
        [draft_series.slug, published_series.slug, empty_series.slug],
      )
      tabs = html.css("[data-testid='dashboard-series-status-tabs'] a")
      expect(tabs.detect { |a| a.text == "Empty" }["href"])
        .to eq(dashboard_series_path(filter: "empty", sort: "name-asc"))

      get dashboard_series_path, params: { filter: "empty", sort: "posts-desc" }
      html = Nokogiri::HTML(response.body)
      expect(html.css("#user-dashboard li h3").map { |h| h.text.strip }).to eq([empty_series.slug])
      expect(html.at_css("#dashboard_series_sort option[value='posts-desc']")).to be_nil

      get dashboard_series_path, params: { filter: "published" }
      html = Nokogiri::HTML(response.body)
      expect(html.css("#user-dashboard li h3").map { |h| h.text.strip }).to eq([published_series.slug])
      active_tab = html.at_css("[data-testid='dashboard-series-status-tabs'] a[aria-current='page']")
      expect(active_tab&.text).to eq("Published")

      get dashboard_series_path, params: { filter: "draft" }
      expect(Nokogiri::HTML(response.body).css("#user-dashboard li h3").map { |h| h.text.strip })
        .to eq([draft_series.slug])

      get dashboard_series_path, params: { q: "RUBY" }
      expect(Nokogiri::HTML(response.body).css("#user-dashboard li h3").map { |h| h.text.strip })
        .to eq([published_series.slug])

      get dashboard_series_path, params: { filter: "published", q: "r_by" }
      html = Nokogiri::HTML(response.body)
      expect(html.css("#user-dashboard li")).to be_empty
      expect(response.body).to include("No series match “r_by”.")
      expect(html.at_css(".dashboard-empty a")["href"]).to eq(dashboard_series_path(filter: "published"))

      get dashboard_series_path, params: { filter: ["draft"], sort: ["name-asc"], q: { term: "x" } }
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "shows a recovery link when a status filter has no matches and preserves locales", :aggregate_failures do
      pub = create(:collection, user: user, slug: "guide-fr")
      create(:article, :past, user: user, with_collection: pub, past_published_at: 1.day.ago)

      get dashboard_series_path, params: { filter: "empty", sort: "name-asc" }
      html = Nokogiri::HTML(response.body)
      expect(response.body).to include("No empty series here.")
      expect(html.at_css(".dashboard-empty a")["href"]).to eq(dashboard_series_path(sort: "name-asc"))

      empty = create(:collection, user: user, slug: "vide-fr")

      get dashboard_series_path(locale: "fr")
      html = Nokogiri::HTML(response.body)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.body).to include("Publiées", "Brouillons", "Vides")
      expect(html.at_css("#user-dashboard form[role='search']")["action"]).to eq("/locale/fr/dashboard/series")
      expect(html.at_css("h3 a")["href"]).to eq("/locale/fr/#{user.username}/series/#{pub.id}")
      expect(html.at_css("#user-dashboard details form")["action"]).to eq("/locale/fr/dashboard/series/#{empty.id}")

      get dashboard_series_path(locale: "pt")
      html = Nokogiri::HTML(response.body)
      expect(response.body).to include("Publicadas", "Rascunhos", "Vazias")
      expect(html.at_css("#user-dashboard form[role='search']")["action"]).to eq("/locale/pt/dashboard/series")

      get "/locale/xx/dashboard/series"
      html = Nokogiri::HTML(response.body)
      expect(html.at_css("#user-dashboard form[role='search']")["action"]).to eq("/dashboard/series")
      expect(html.at_css("[data-testid='dashboard-series-status-tabs'] a")["href"]).to eq("/dashboard/series")

      delete dashboard_series_collection_path(empty, locale: "fr")
      expect(response).to redirect_to("/locale/fr/dashboard/series")
    end
  end
end
