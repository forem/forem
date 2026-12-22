require "rails_helper"

RSpec.describe "Podcast Episodes Index Spec" do
  describe "GET podcast episodes index" do
    it "renders page with proper sidebar" do
      get "/pod"
      expect(response.body).to include(I18n.t("views.podcasts.suggest_a_podcast"))
    end

    it "shows reachable published episodes with links and published_at", :aggregate_failures do
      episode1 = create(:podcast_episode, title: "SuperMario", published_at: 7.hours.ago)
      episode2 = create(:podcast_episode, published_at: 7.days.ago)
      unpublished_podcast = create(:podcast, reachable: true, published: false)
      unreachable_episode = create(
        :podcast_episode,
        podcast: unpublished_podcast,
        reachable: false,
        title: "I'm unreachable",
      )
      unpublished_episode = create(:podcast_episode, podcast: unpublished_podcast)

      get "/pod"
      doc = Nokogiri::HTML(response.body)
      main_content = doc.at_css("#main-content")

      expect(response.body).to include("SuperMario")
      expect(response.body).not_to include("unreachable")
      expect(main_content.at_css("a[href='#{episode1.path}']")).to be_present
      expect(main_content.at_css("a[href='#{episode2.path}']")).to be_present
      expect(main_content.at_css("a[href='#{unreachable_episode.path}']")).to be_nil
      expect(main_content.at_css("a[href='#{unpublished_episode.path}']")).to be_nil
      expect(main_content.at_css("time.published-at")).to be_present
      expect(main_content.at_css("span.time-ago-indicator-initial-placeholder")).to be_present
    end

    it "shows featured podcasts area if there are any" do
      podcast = create(:podcast, featured: true, published: true)
      create(:podcast_episode, title: "SuperMario", podcast: podcast)
      get "/pod"
      expect(response.body).to include(I18n.t("views.podcasts.featured_shows"))
    end

    it "does not show featured podcasts area if there are not any" do
      get "/pod"
      expect(response.body).not_to include(I18n.t("views.podcasts.featured_shows"))
    end

    it "sets proper surrogate key" do
      pe = create(:podcast_episode)
      get "/pod"
      expect(response.headers["Surrogate-Key"]).to eq("podcast_episodes_all podcast_episodes/#{pe.id}")
    end

    it "redirects /podcasts to /pod" do
      get "/podcasts"
      expect(response.body).to redirect_to(pod_path)
    end
  end

  describe "Following feed and search" do
    def fetch_doc(path, **opts)
      get(path, **opts)
      Nokogiri::HTML(response.body)
    end

    let(:viewer) { create(:user) }
    let!(:ruby_show) { create(:podcast, title: "Ruby Weekly Radio", description: "Rails deep dives", featured: true) }
    let!(:rust_show) { create(:podcast, title: "Rust Station", description: "Systems programming") }
    let!(:ruby_episode) do
      create(:podcast_episode, podcast: ruby_show, title: "ActiveRecord Tips", published_at: 2.hours.ago)
    end
    let!(:rust_episode) do
      create(:podcast_episode, podcast: rust_show, title: "Async Lifetimes", published_at: 1.hour.ago)
    end

    it "filters to followed podcasts with no-store caching and handles signed-out fallback", :aggregate_failures do
      viewer.follow(ruby_show)
      unpublished_show = create(:podcast, title: "Hidden Show", published: false)
      create(:podcast_episode, podcast: unpublished_show, title: "Secret Episode")
      viewer.follow(unpublished_show)

      doc = fetch_doc(pod_path(filter: "following"))
      expect(doc.at_css("[data-testid='podcasts-filter-nav']")).to be_nil
      expect(doc.text).to include(ruby_episode.title, rust_episode.title)

      sign_in viewer
      doc = fetch_doc(pod_path)
      expect(doc.at_css("[data-testid='podcasts-filter-nav'] a[aria-current='page']").text.strip).to eq("All podcasts")
      expect(doc.css("[data-testid='podcasts-filter-nav'] a").pluck("href")).to eq(
        [pod_path, pod_path(filter: "following")],
      )
      expect(doc.at_css(".media-card__artwork img")["loading"]).to eq("eager")

      doc = fetch_doc(pod_path(filter: "following"))
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
      expect(response.headers["Surrogate-Key"]).to be_nil
      expect(doc.at_css("[data-testid='podcasts-filter-nav'] a[aria-current='page']").text.strip).to eq("Following")
      expect(doc.at_css("a[href='#{ruby_episode.path}']")).to be_present
      expect(doc.text).to include(ruby_episode.title, ruby_show.title)
      expect(doc.text).not_to include(rust_episode.title, rust_show.title, unpublished_show.title, "Featured shows")
    end

    it "searches shows, ignores blank or non-string queries, and escapes empty states", :aggregate_failures do
      doc = fetch_doc(pod_path(q: "  rails  "))
      expect(doc.at_css("h1").text.strip).to eq("Search results for rails")
      expect(doc.at_css("#podcast-search")["value"]).to eq("rails")
      expect(doc.at_css("[data-testid='podcasts-search-summary']").text).to include("1 matching podcast")
      expect(doc.at_css("[data-testid='podcasts-clear-search']")["href"]).to eq(pod_path)
      expect(doc.at_css("[data-testid='podcasts-browse-grid']").text).to include(ruby_show.title)
      expect(doc.text).to include(ruby_episode.title)
      expect(doc.text).not_to include(rust_show.title, rust_episode.title, "Featured shows")

      doc = fetch_doc(pod_path(q: "<b>missing</b>"))
      empty_state = doc.at_css("[data-testid='podcasts-empty-state']")
      expect(doc.at_css("[data-testid='podcasts-search-summary']")).to be_nil
      expect(empty_state.text).to include('No podcasts match "<b>missing</b>".')
      expect(empty_state.at_css("b")).to be_nil
      expect(empty_state.at_css("[data-testid='podcasts-clear-search']")["href"]).to eq(pod_path)

      doc = fetch_doc(pod_path(q: "a" * 150))
      expect(doc.at_css("#podcast-search")["value"]).to eq("a" * PodcastEpisodesController::MAX_QUERY_LENGTH)

      ["   ", ["rails"]].each do |ignored_query|
        doc = fetch_doc(pod_path, params: { q: ignored_query })
        expect(doc.at_css("h1").text.strip).to eq("Podcasts")
        expect(doc.at_css("[data-testid='podcasts-search-summary']")).to be_nil
      end
    end

    it "combines Following with search and preserves en, fr, and pt locales", :aggregate_failures do
      sign_in viewer
      doc = fetch_doc(pod_path(locale: "fr", filter: "following"))
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
      expect(doc.at_css("[data-testid='podcasts-empty-state']").text).to include(
        I18n.t("views.podcasts.empty.following", locale: :fr),
      )
      expect(doc.at_css("[data-testid='podcasts-browse-all']")["href"]).to eq(pod_path(locale: "fr"))
      expect(doc.css("[data-testid='podcasts-filter-nav'] a").pluck("href")).to eq(
        [pod_path(locale: "fr"), pod_path(locale: "fr", filter: "following")],
      )

      doc = fetch_doc(pod_path(locale: "fr", q: "missing"))
      expect(doc.at_css("[data-testid='podcasts-search-summary']")).to be_nil
      expect(doc.at_css("[data-testid='podcasts-filter-nav']")).to be_present
      expect(doc.text).not_to include("1 podcast correspondant")
      expect(I18n.t("views.podcasts.search.results_count.one", count: 0, locale: :fr)).to eq("0 podcast correspondant")

      viewer.follow(ruby_show)
      doc = fetch_doc(pod_path(locale: "pt", filter: "following", q: "rust"))
      expect(doc.at_css("[data-testid='podcasts-search-summary']")).to be_nil
      expect(doc.at_css("[data-testid='podcasts-filter-nav']")).to be_present
      expect(doc.at_css("#main-content form[role='search']")["action"]).to eq(pod_path(locale: "pt"))
      expect(doc.at_css("#main-content form[role='search'] input[name='filter']")["value"]).to eq("following")
      expect(doc.at_css("[data-testid='podcasts-empty-state']").text).to include(
        I18n.t("views.podcasts.empty.following_search", locale: :pt, q: "rust"),
      )
      expect(doc.at_css("[data-testid='podcasts-empty-state'] [data-testid='podcasts-clear-search']")["href"]).to eq(
        pod_path(locale: "pt", filter: "following"),
      )
      expect(doc.at_css("[data-testid='podcasts-search-all']")["href"]).to eq(pod_path(locale: "pt", q: "rust"))

      doc = fetch_doc("/locale/xx/pod?q=rails")
      expect(doc.at_css("#main-content form[role='search']")["action"]).to eq(pod_path)
    end
  end
end
