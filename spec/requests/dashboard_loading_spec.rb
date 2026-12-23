require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Dashboard loading" do
  # Group setup runs before the per-example subforem reset. Re-fetch shared accounts
  # and organizations after rollback so mutations, roles, and associations stay local.
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user)
  end
  let_it_be(:other_user, refind: true) { create(:user) }
  let_it_be(:super_admin, refind: true) { create(:user, :super_admin) }
  let_it_be(:organization, refind: true) { create(:organization) }
  let(:article) { create(:article, user: user) }
  let(:document_cache) { {}.compare_by_identity }

  # Dashboard loading views under test do not render user profiles/avatars or article tags/main images;
  # omit them by default here unless a test explicitly passes those traits or options.
  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    Array.new(amount) { create(name, *traits, **options) }
  end

  def document
    document_cache[response] ||= Nokogiri::HTML(response.body)
  end

  def dashboard_queries(&block)
    queries = []
    collect = lambda do |*, payload|
      queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached]
    end
    ActiveSupport::Notifications.subscribed(collect, "sql.active_record", &block)
    queries
  end

  describe "private dashboard data" do
    let_it_be(:article, refind: true) { create(:article, user: user) }

    it "requires authentication for counts, totals, and additional batches", :aggregate_failures do
      get dashboard_path(format: :json)
      expect(response).to have_http_status(:unauthorized)
      get dashboard_sidebar_path(format: :json)
      expect(response).to have_http_status(:unauthorized)
      get dashboard_following_tags_path(mode: "list")
      expect(response).to redirect_to("/magic_links/new")
    end

    it "rechecks organization access on the JSON request" do
      sign_in user
      expect do
        get "/dashboard/organization/#{organization.id}.json"
      end.to raise_error(Pundit::NotAuthorizedError)
    end

    it "keeps the navigation personal when an administrator views another author's totals", :aggregate_failures do
      article.update_columns(page_views_count: 820, comments_count: 6)
      sign_in super_admin

      get dashboard_show_user_path(user.username)
      expect(document.css("a[data-metric]")).to be_empty
      expect(document.css("div[data-metric]").size).to eq(3)
      url = document.at_css("[data-dashboard-url]")["data-dashboard-url"]
      expect(url).to eq(dashboard_show_user_path(user.username, format: :json))
      get url
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body.dig("summary", "views")).to eq(820)
      expect(response.parsed_body.dig("counts", "posts")).to eq(0)
    end

    it "retains the author when an admin changes post type or archive state", :aggregate_failures do
      article.update_columns(archived: true)
      sign_in super_admin
      get dashboard_show_user_path(user.username, q: "rails", sort: "views-desc")
      links = document.css(".dashboard-toolbar__link").map { |node| URI.parse(node["href"]) }
      expect(links.map(&:path).uniq).to eq([dashboard_show_user_path(user.username)])
      expect(links.map { |link| Rack::Utils.parse_query(link.query) }).to contain_exactly(
        { "state" => "status", "q" => "rails", "sort" => "views-desc" },
        { "filter" => "archived", "q" => "rails", "sort" => "views-desc" },
      )
    end

    it "ignores a supplied username for an ordinary viewer", :aggregate_failures do
      article.update_columns(page_views_count: 730)
      sign_in other_user
      get dashboard_show_user_path(user.username, format: :json)
      expect(response.parsed_body.dig("counts", "posts")).to eq(0)
      expect(response.parsed_body.dig("summary", "views")).to be_nil
    end

    it "keeps low view counts out of both markup and JSON at the display thresholds", :aggregate_failures do
      article.update_columns(page_views_count: 25)
      sign_in user
      get dashboard_path
      expect(document.css("a[data-metric]").pluck("href")).to eq([dashboard_analytics_path] * 3)
      stat = document.at_css('[data-stat="views"]')
      expect(stat["data-value"]).to eq("")
      expect(stat.text).to include(I18n.t("views.dashboard.article.views.lt_25"))

      article.update_columns(page_views_count: 500)
      get dashboard_path(format: :json)
      expect(response.parsed_body.dig("summary", "views")).to be_nil

      article.update_columns(page_views_count: 501)
      get dashboard_path(format: :json, filter: "archived", q: "not the title", page: 2)
      expect(response.parsed_body.dig("summary", "views")).to eq(501)
    end

    it "preserves the exact value of compact counts across supported locales", :aggregate_failures do
      article.update_columns(page_views_count: 76_543_210)
      sign_in user

      {
        "en" => ["76.5M", "76,543,210"],
        "fr" => ["76,5\u202FM", "76\u202F543\u202F210"],
        "pt" => ["76,5\u202Fmi", "76.543.210"]
      }.each do |locale, (short, exact)|
        get dashboard_path(locale: locale)
        views = document.at_css('[data-stat="views"]')
        expect(views["data-value"]).to eq("76543210")
        expect(views.at_css('span[aria-hidden="true"]').text).to eq(short)
        expect(views.at_css("span[title]")["title"]).to eq(exact)
        expect(views.css(".screen-reader-only").map(&:text)).to include(exact)
      end
    end

    it "keeps private count requests out of the HTML and global layout on InstantClick", :aggregate_failures do
      sign_in user
      get dashboard_path(i: "i")
      expect(document.at_css('#page-content link[href*="dashboard_page"]')).to be_present
      expect(document.css('#page-content script[src*="/dashboard-"]').size).to eq(1)
      expect(document.css(".dashboard-nav a[href]").pluck("href")).to include(dashboard_following_tags_path)
      expect(response.body).not_to include("dashboard-mobile-sidebar-wrapper", "dashboard-main-sidebar-wrapper")
      expect(document.css("#mobile_nav_dashboard").size).to eq(1)
    end

    it "uses the selected post type without changing the full-post count", :aggregate_failures do
      article.update_columns(comments_count: 10)
      create(:article, user: user, type_of: "status", body_markdown: "", main_image: nil,
                       comments_count: 2, with_main_image: false, with_tags: false)
      sign_in user
      get dashboard_path(state: "status", sort: "views-desc")
      url = document.at_css("[data-dashboard-url]")["data-dashboard-url"]
      expect(url).to eq("/dashboard.json?state=status")
      get url
      expect(response.parsed_body.dig("summary", "comments")).to eq(2)
      expect(response.parsed_body.dig("counts", "posts")).to eq(1)
    end

    it "renders navigation immediately without computing aggregate badges on a follow page", :aggregate_failures do
      article
      sign_in user
      queries = dashboard_queries { get dashboard_following_users_path }

      expect(document.at_css(".dashboard-nav a[aria-current]")["href"]).to eq(dashboard_following_users_path)
      expect(document.at_css("#mobile_nav_dashboard option[selected]")["value"]).to eq(dashboard_following_users_path)
      expect(queries.grep(/SELECT (?:COUNT|SUM).*FROM "(?:articles|collections|follows)"/i)).to be_empty
      get document.at_css("[data-dashboard-url]")["data-dashboard-url"]

      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.parsed_body.keys).to eq(["counts"])
      expect(response.parsed_body["counts"]).to include("posts" => 1, "following_tags" => 0, "hidden_tags" => 0)
      expect(response.parsed_body["counts"]).not_to have_key("embed_pages")
    end
  end

  describe "finding posts" do
    before { sign_in user }

    it "searches literal titles case-insensitively within the active scope", :aggregate_failures do
      article.update_columns(title: "Ruby at 100%_ready")
      create(:article, user: user, title: "Ruby at 100 percent ready")
      create(:article, user: user, title: "Old 100%_ready", archived: true)
      create(:article, user: other_user, title: "Someone else's 100%_ready")

      get dashboard_path(q: " 100%_READY ", sort: "comments-desc")
      expect(document.css(".dashboard-story h3 a").map { |link| link.text.strip }).to eq([article.title])
      expect(document.at_css("#dashboard-search")["value"]).to eq("100%_READY")
      expect(document.at_css("#dashboard_sort option[selected]")["value"]).to eq("comments-desc")

      get dashboard_path(q: "100%_ready", filter: "archived")
      expect(document.css(".dashboard-story h3 a").map { |link| link.text.strip }).to eq(["Old 100%_ready"])
      expect(document.at_css('input[name="filter"]')["value"]).to eq("archived")
    end

    it "escapes a missing title and keeps the organization when clearing the search", :aggregate_failures do
      create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
      url = "/dashboard/organization/#{organization.id}"
      get url, params: { q: "<b>Missing</b>" }
      expect(document.at_css(".dashboard-empty").text).to include("<b>Missing</b>")
      expect(document.at_css(".dashboard-empty b")).to be_nil
      expect(URI.parse(document.at_css(".dashboard-empty a")["href"]).path).to eq(url)
    end

    it "renders the organization author roster only once and preserves the form targets", :aggregate_failures do
      create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
      articles = create_list(:article, 2, user: user, organization: organization)
      get "/dashboard/organization/#{organization.id}"

      expect(document.css("a[data-metric]").pluck("href")).to eq([dashboard_analytics_org_path(organization.id)] * 3)
      expect(document.css("template#dashboard-authors option").pluck("value")).to eq([user.id.to_s])
      expect(document.css("form.dashboard-byline select option")).to be_empty
      paths = articles.map { |post| article_path(post) }
      expect(document.css("form.dashboard-byline").pluck("action")).to match_array(paths)
      expect(document.css("[data-coauthors-retry]").size).to eq(2)
    end
  end

  describe "follow batches" do
    let_it_be(:third_user, refind: true) { create(:user) }

    it "uses a stable tie breaker, looks ahead once and returns only the requested fragment", :aggregate_failures do
      sign_in user
      timestamp = 1.day.ago
      follows = [other_user, super_admin, third_user].map do |followed_user|
        create(:follow, follower: user, followable: followed_user, created_at: timestamp)
      end
      get dashboard_following_users_path(per_page: 2, offset: -1)
      first_batch = follows.reverse.take(2).map { |follow| "follows-#{follow.id}" }
      expect(document.css("#following-wrapper > div").pluck("id")).to eq(first_batch)
      more = document.at_css("[data-dashboard-more] a")["href"]
      expect(document.at_css("[data-dashboard-more] a")["data-refresh-label"])
        .to eq(I18n.t("views.dashboard.refresh_list"))
      expect(document.at_css("[data-dashboard-more] [role='status']")["data-refresh-message"])
        .to eq(I18n.t("views.dashboard.refresh_list_message"))
      expect(Rack::Utils.parse_query(URI.parse(more).query)).to include("offset" => "2", "per_page" => "2")
      get "#{more}&mode=list"

      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(document.css("#following-wrapper > div").pluck("id")).to eq(["follows-#{follows.first.id}"])
      expect(document.at_css("[data-dashboard-more], main, script, .dashboard-nav")).to be_nil
    end

    it "bounds oversized requests and ignores malformed batch sizes", :aggregate_failures do
      sign_in user
      stub_const("DashboardsController::LIMIT_PER_PAGE_MAX", 1)
      [other_user, super_admin].each { |followed_user| create(:follow, follower: user, followable: followed_user) }
      get dashboard_following_users_path(per_page: 999)
      expect(document.css("#following-wrapper > div").size).to eq(1)
      get dashboard_following_users_path(per_page: "bad")
      expect(document.css("#following-wrapper > div").size).to eq(2)
      get dashboard_following_users_path(offset: "9" * 30)
      expect(response).to have_http_status(:ok)
      expect(document.css("#following-wrapper > div")).to be_empty
    end
  end

  describe "import history" do
    it "filters to a viewer-owned source, aggregates once, and uses unique form fields", :aggregate_failures do
      allow(Feeds::ValidateUrl).to receive(:call).and_return(true)
      first = create(:feed_source, user: user, feed_url: "https://example.com/one")
      second = create(:feed_source, user: user, feed_url: "https://example.com/two", status: :failing)
      create(:feed_source, user: user, feed_url: "https://example.com/three", status: :inactive)
      create(:feed_import_log, user: user, feed_source: first, items_imported: 13)
      log = create(:feed_import_log, user: user, feed_source: second, items_imported: 2)
      create(:feed_import_item, :imported, import_log: log, article: article)
      sign_in user

      queries = dashboard_queries { get dashboard_feed_imports_path }
      expect(document.text).to include(I18n.t("views.dashboard.feed_imports.health.failing"))
      expect(queries.grep(/SUM\(items_imported\)/i).size).to eq(1)
      expect(queries.grep(/FROM "articles"/i).join).not_to include('"articles"."body_markdown"')
      expect(document.at_css(".dashboard-feed-items a")["href"]).to eq(article.path)
      ids = document.css(".dashboard-feed-form [id]").pluck("id")
      expect(ids).to eq(ids.uniq)

      get dashboard_feed_imports_path(source_id: first.id)
      expect(document.at_css(".dashboard-feed-totals dd").text).to eq("13")
      expect(document.text).not_to include(I18n.t("views.dashboard.feed_imports.health.failing"))
      get dashboard_feed_imports_path(feed_source_id: second.id)
      expect(document.at_css(".dashboard-feed-totals dd").text).to eq("2")
    end
  end
end
