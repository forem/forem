require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Dashboards" do
  # Group setup runs before the per-example subforem reset. Re-fetch shared accounts
  # and organizations after rollback so mutations, roles, and associations stay local.
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user)
  end
  let_it_be(:second_user, refind: true) { create(:user) }
  let_it_be(:organization, refind: true) { create(:organization) }

  let(:article) { create(:article, user: user) }
  let(:unpublished_article) { create(:article, user: user, published: false) }
  let(:scheduled_article) { create(:article, user: user, published_at: 2.days.from_now) }

  # Dashboard views under test do not render user profiles/avatars or article tags/main images;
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

  describe "GET /dashboard" do
    context "when not logged in" do
      it "redirects to /enter" do
        get "/dashboard"
        expect(response).to redirect_to("/magic_links/new")
      end
    end

    context "when logged in" do
      before do
        sign_in user
      end

      it "renders published, draft, and scheduled rows, language, links, mobile nav, and no single-page pagination",
         :aggregate_failures do
        article.update_column(:language, :es)
        unpublished_article
        scheduled_article
        get "/dashboard"

        expect(response.body).to include(
          CGI.escapeHTML(article.title), "Stats", "#{article.path}/stats", "Analytics", "Language:", "Spanish",
          "Draft", "#{unpublished_article.path}/delete_confirm",
          "Scheduled", "#{scheduled_article.path}/delete_confirm", "Delete"
        )

        html = Nokogiri::HTML(response.body)
        expect(html.at_css("nav.pagination")).to be_nil
        mobile_option_values = html.css("select#mobile_nav_dashboard option").pluck("value")
        expect(mobile_option_values).to include(
          "/dashboard",
          dashboard_series_path,
          "/dashboard/user_followers",
          "/dashboard/following_tags",
          "/dashboard/following_users",
          "/dashboard/following_organizations",
        )
      end

      it "displays the scheduled publication date and year for scheduled cross-posts", :aggregate_failures do
        Timecop.freeze(Time.utc(2026, 12, 30, 12, 0, 0)) do
          Time.use_zone("UTC") do
            cross_year_post = create(:article, user: user, title: "Next Year Crosspost", published: true,
                                               published_at: Time.utc(2027, 1, 1, 12, 0, 0))
            cross_year_post.update_columns(
              published_from_feed: true,
              canonical_url: "https://example.com/cross-year",
              crossposted_at: Time.utc(2026, 12, 25, 12, 0, 0),
            )

            same_year_post = create(:article, user: user, title: "Same Year Crosspost", published: true,
                                              published_at: Time.utc(2026, 12, 31, 12, 0, 0))
            same_year_post.update_columns(
              published_from_feed: true,
              canonical_url: "https://example.com/same-year",
              crossposted_at: Time.utc(2026, 12, 25, 12, 0, 0),
            )

            get "/dashboard", params: { filter: "scheduled" }
            expect(response).to have_http_status(:ok)

            html = Nokogiri::HTML(response.body)
            rows_by_title = html.css(".js-dashboard-story").index_by { |row| row.at_css("h3 a").text.strip }

            cross_year_time = rows_by_title.fetch("Next Year Crosspost").at_css(".js-dashboard-story-details time")
            expect(rows_by_title.fetch("Next Year Crosspost").at_css(".js-dashboard-story-details").text)
              .to include("Scheduled:")
            expect(cross_year_time["datetime"]).to eq("2027-01-01T12:00:00Z")
            expect(cross_year_time["class"]).to eq("date")
            expect(cross_year_time.text.strip).to eq("Jan 1, 2027")

            same_year_time = rows_by_title.fetch("Same Year Crosspost").at_css(".js-dashboard-story-details time")
            expect(same_year_time["datetime"]).to eq("2026-12-31T12:00:00Z")
            expect(same_year_time["class"]).to eq("date-no-year")
            expect(same_year_time.text.strip).to eq("Dec 31")
          end
        end
      end

      it "renders subscriptions for articles with subscriptions" do
        allow(user).to receive(:has_role?).and_call_original
        allow(user).to receive(:has_role?).with(:restricted_liquid_tag,
                                                LiquidTags::UserSubscriptionTag).and_return(true)
        article_with_user_subscription_tag = create(:article, user: user, with_user_subscription_tag: true)
        create(:user_subscription,
               subscriber: second_user,
               subscriber_email: second_user.email,
               author: article_with_user_subscription_tag.user,
               user_subscription_sourceable: article_with_user_subscription_tag)

        get "/dashboard"
        expect(response.body).to include "Subscriptions"
      end

      it "does not render a link to upload a video when enable_video_upload is false or for a recent user",
         :aggregate_failures do
        allow(Settings::General).to receive(:enable_video_upload).and_return(false)
        get dashboard_path
        expect(response.body).not_to include("Upload a video")

        allow(Settings::General).to receive(:enable_video_upload).and_return(true)
        get dashboard_path
        expect(response.body).not_to include("Upload a video")
      end

      it "computes summary totals in a single aggregate query and omits heavy article columns", :aggregate_failures do
        create(:article, user: user, public_reactions_count: 12, comments_count: 4, page_views_count: 300)
        create(:article, user: user, archived: true, public_reactions_count: 8, comments_count: 3,
                         page_views_count: 250)

        article_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          article_queries << sql if sql.include?('FROM "articles"') && payload[:name] != "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/dashboard"
        end

        expect(response).to have_http_status(:ok)
        expect(article_queries.grep(/SUM\(/i)).to be_empty
        expect(response.body).to include('data-dashboard-url="/dashboard.json"')
        expect(response.body).not_to include("fetch('/dashboard/sidebar")

        page_query = article_queries.detect { |sql| sql.include?("ORDER BY") && sql.include?("LIMIT") }
        expect(page_query).to be_present
        expect(page_query).not_to include('"articles".*')
        expect(page_query).to include('"articles"."title"')
        loaded_keys = assigns(:articles).first.attributes.keys
        DashboardsController::UNRENDERED_ARTICLE_COLUMNS.each do |column|
          expect(page_query).not_to include("\"articles\".\"#{column}\"")
          expect(loaded_keys).not_to include(column)
        end

        article_queries.clear
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get "/dashboard.json" }

        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(response.parsed_body["summary"]).to eq("reactions" => 20, "comments" => 7, "views" => 550)
        expect(response.parsed_body.dig("counts", "posts")).to eq(1)
        expect(article_queries.grep(/SUM\(/i).size).to eq(1)
        expect(article_queries.grep(/SELECT COUNT|ORDER BY/i)).to be_empty

        get "/dashboard.json", params: { state: "status" }
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["summary"]).to eq("reactions" => 0, "comments" => 0, "views" => nil)
        expect(response.parsed_body.dig("counts", "posts")).to eq(1)
      end
    end

    context "when logged in with many archived posts" do
      before do
        stub_const("DashboardsController::ARTICLES_PER_PAGE", 2)
        sign_in user

        2.times do |i|
          create(:article, user: user, title: "Archived Post #{i}", archived: true,
                           created_at: Time.current - i.minutes)
        end

        3.times do |i|
          create(:article, user: user, title: "Visible Post #{i}", created_at: 1.day.ago - i.minutes)
        end
      end

      it "paginates unarchived posts across pages and shows only archived posts with archived filter",
         :aggregate_failures do
        get "/dashboard"

        expect(response.body).to include("Visible Post 0", "Visible Post 1")
        expect(Nokogiri::HTML(response.body).at_css("nav.pagination")).to be_present
        expect(response.body).not_to include("Archived Post 0", "Visible Post 2")
        expect(response.body.scan("spec__dashboard-story").size).to eq(2)

        get "/dashboard", params: { page: 2 }

        expect(response.body).to include("Visible Post 2")
        expect(response.body).not_to include("Archived Post 0")

        get "/dashboard", params: { filter: "archived" }

        expect(response.body).to include("Archived Post 0", "Archived Post 1")
        expect(response.body).not_to include("Visible Post 0")

        html = Nokogiri::HTML(response.body)
        expect(html.css(".story-archived")).to be_present
        expect(html.css(".story-archived.hidden")).to be_empty
      end
    end

    context "when filtering posts by publication status" do
      let_it_be(:published_post, refind: true) { create(:article, user: user, title: "Live Guide") }
      let_it_be(:draft_post, refind: true) { create(:article, user: user, title: "Ruby Draft", published: false) }
      let_it_be(:sooner_scheduled, refind: true) do
        create(:article, user: user, title: "Launch Sooner", published_at: 1.day.from_now)
      end

      let(:later_scheduled) { create(:article, user: user, title: "Launch Later", published_at: 4.days.from_now) }
      let(:archived_draft) { create(:article, user: user, title: "Archived Draft", published: false, archived: true) }
      let(:parsed_body_cache) { {}.compare_by_identity }

      before { sign_in user }

      def parsed_body = parsed_body_cache[response] ||= Nokogiri::HTML(response.body)
      def story_titles = parsed_body.css(".dashboard-story h3 a").map { |link| link.text.strip }
      def status_nav = parsed_body.at_css("[data-testid='dashboard-status-tabs']")
      def tab_queries = status_nav.css("a").map { |link| Rack::Utils.parse_query(URI.parse(link["href"]).query) }
      def sort_values = parsed_body.css("#dashboard_sort option").pluck("value")
      def selected_sort = parsed_body.at_css("#dashboard_sort option[selected]")&.[]("value")
      def empty_link = parsed_body.at_css(".dashboard-empty a")["href"]

      it "filters by status, ignores unknown filters, and hides tabs in archive", :aggregate_failures do
        all_titles = [sooner_scheduled, draft_post, published_post].map(&:title)
        archived_draft
        { nil => ["All", all_titles], "published" => ["Published", [published_post.title]],
          "DRAFT" => ["Drafts", [draft_post.title]], "scheduled" => ["Scheduled", [sooner_scheduled.title]],
          "unknown" => ["All", all_titles] }.each do |filter_param, (active_label, expected_titles)|
          get dashboard_path, params: { filter: filter_param }.compact
          expect(response).to have_http_status(:ok)
          expect(status_nav.css("a").map { |link| link.text.strip }).to eq(%w[All Published Drafts Scheduled])
          expect(status_nav.at_css("a[aria-current='page']").text.strip).to eq(active_label)
          expect(story_titles).to match_array(expected_titles)
        end

        get dashboard_path, params: { filter: "archived" }
        expect(status_nav).to be_nil
        expect(story_titles).to eq([archived_draft.title])
      end

      it "preserves search and handles published sorts across dropdown, drafts, and scheduled", :aggregate_failures do
        draft_options = %w[creation-desc views-desc reactions-desc comments-desc]
        scheduled_titles = [later_scheduled, sooner_scheduled].map(&:title)

        get dashboard_path, params: { filter: "draft", q: "Ruby", sort: "published-desc", i: "i" }
        expect(story_titles).to eq([draft_post.title])
        expect(parsed_body.at_css('input[name="filter"]')["value"]).to eq("draft")
        expect(sort_values).to eq(draft_options)
        expect(selected_sort).to be_nil
        expect(tab_queries).to eq([{ "q" => "Ruby" }, { "filter" => "published", "q" => "Ruby" },
                                   { "filter" => "draft", "q" => "Ruby" }, { "filter" => "scheduled", "q" => "Ruby" }])
        { "views-desc" => "views-desc", "published" => nil, "published-asc" => nil }.each do |sort_param, selected|
          get dashboard_path, params: { filter: "draft", sort: sort_param }
          expect(story_titles).to eq([draft_post.title])
          expect(sort_values).to eq(draft_options)
          expect(selected_sort).to eq(selected)
        end
        get dashboard_path, params: { filter: "draft", q: "Missing", sort: "published-desc" }
        expect(empty_link).to eq(dashboard_path(filter: "draft"))
        get dashboard_path, params: { filter: "draft", page: 2 }
        expect(URI.parse(status_nav.css("a").first["href"]).query).to be_nil

        get dashboard_path, params: { filter: "scheduled", q: "Launch", sort: "published-desc", i: "i" }
        expect(story_titles).to eq(scheduled_titles)
        expect(selected_sort).to eq("published-desc")
        expect(tab_queries).to eq(
          [{ "q" => "Launch" }, { "filter" => "published", "q" => "Launch", "sort" => "published-desc" },
           { "filter" => "draft", "q" => "Launch" },
           { "filter" => "scheduled", "q" => "Launch", "sort" => "published-desc" }],
        )
        { "published-asc" => [scheduled_titles.reverse, "published-asc"],
          "published" => [scheduled_titles, "published-desc"],
          "published-foo-asc" => [scheduled_titles, "published-desc"] }.each do |sort_param, (expected, selected)|
          get dashboard_path, params: { filter: "scheduled", sort: sort_param }
          expect(story_titles).to eq(expected)
          expect(sort_values).to eq([draft_options.first, "published-desc", "published-asc", *draft_options[1..]])
          expect(selected_sort).to eq(selected)
        end
        { "published-asc" => "published-asc", "published" => "published-desc" }.each do |sort_param, selected|
          get dashboard_path, params: { filter: "published", sort: sort_param }
          expect(selected_sort).to eq(selected)
        end
      end

      it "renders localized empty states, hides empty tabs, and drops published sorts on All", :aggregate_failures do
        sign_in second_user
        get dashboard_path
        expect(status_nav).to be_nil

        empty_state_post = create(:article, user: second_user, title: "Live Guide")
        %w[draft scheduled].each do |status|
          get dashboard_path, params: { filter: status }
          expect(status_nav.at_css("a[aria-current='page']")).to be_present
          expect(response.body).to include(I18n.t("views.dashboard.posts.status.empty.#{status}"))
          expect(empty_link).to eq(dashboard_path)
        end
        { "fr" => "draft", "pt" => "scheduled" }.each do |locale, status|
          get dashboard_path(locale: locale, filter: status)
          expect(response.body).to include(I18n.t("views.dashboard.posts.status.empty.#{status}", locale: locale))
        end

        empty_state_post.update_columns(published: false, published_at: nil)
        %w[published-desc published].each do |sort_param|
          get dashboard_path(locale: "fr"), params: { filter: "scheduled", sort: sort_param }
          expect([status_nav.css("a").first["href"], empty_link]).to all(eq(dashboard_path(locale: "fr")))
        end
        get dashboard_path(locale: "fr")
        expect(story_titles).to eq([empty_state_post.title])
        expect(parsed_body.at_css(".story-unpublished")).to be_present
        expect(status_nav.at_css("a[aria-current='page']")).to be_present
        get dashboard_path, params: { filter: "scheduled", sort: "views-desc", state: "status" }
        expect([status_nav.css("a").first["href"], empty_link].map { |u| Rack::Utils.parse_query(URI.parse(u).query) })
          .to all(eq("sort" => "views-desc", "state" => "status"))
      end

      it "filters organization dashboard posts by status and keeps the organization path", :aggregate_failures do
        create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
        org_live = create(:article, user: user, organization: organization, title: "Org Live")
        org_draft = create(:article, user: user, organization: organization, title: "Org Draft", published: false)
        create(:article, user: user, organization: organization, title: "Org Old", published: false, archived: true)

        url = "/dashboard/organization/#{organization.id}"
        get url, params: { filter: "draft" }
        expect(story_titles).to eq([org_draft.title])
        expect(status_nav.css("a").map { |link| URI.parse(link["href"]).path }.uniq).to eq([url])
        get url, params: { filter: "published" }
        expect(story_titles).to eq([org_live.title])
        get url, params: { filter: "scheduled", sort: "published-asc" }
        expect(empty_link).to eq(url)
      end
    end

    context "when logged but has no articles nor can create them" do
      it "redirects to /dashboard/following_tags" do
        sign_in user

        # [@jeremyf] I'm choosing not to setup the exact conditions of the data for this to be true.
        # Instead, I'm relying on that function to already be tested.
        #
        # rubocop:disable RSpec/AnyInstance
        # Pundit does not make it easy to stub the policy().method questions so I'm using the any instance antics.
        allow_any_instance_of(ArticlePolicy)
          .to receive(:has_existing_articles_or_can_create_new_ones?)
          .and_return(false)
        # rubocop:enable RSpec/AnyInstance

        get dashboard_path
        expect(response).to redirect_to("/dashboard/following_tags")
      end
    end

    context "when logged in with only draft articles and cannot create new ones" do
      it "does not redirect away from the dashboard" do
        sign_in user
        unpublished_article
        allow(ArticlePolicy).to receive(:limit_post_creation_to_admins?).and_return(true)

        get dashboard_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(unpublished_article.title))
      end
    end

    describe "sidebar sidebar fetch" do
      it "assigns agent_sessions_count and non-archived full posts_count and omits org menu without admin orgs",
         :aggregate_failures do
        sign_in user
        create(:article, user: user)
        create(:article, user: user, type_of: "status", body_markdown: "", main_image: nil)
        create(:article, user: user, archived: true)
        user.reload.update!(agent_sessions_count: 5)

        get "/dashboard/sidebar", params: { state: "show" }, xhr: true

        expect(assigns(:counts)).to include(agent_sessions: 5, posts: 1)
        expect(response.body).to include('<span class="c-indicator">1</span>')
        expect(Nokogiri::HTML(response.body).at_css("details.dashboard-sidebar-orgs")).to be_nil
      end

      it "consolidates admin organization analytics links into a collapsible menu and shows upload video when eligible",
         :aggregate_failures do
        org_two = create(:organization, name: "CodeNewbie")
        create(:organization_membership, type_of_user: :admin, organization: organization, user: user)
        create(:organization_membership, user: user, organization: org_two, type_of_user: "admin")

        Timecop.freeze(Time.current) do
          user.update!(created_at: 3.weeks.ago)
          allow(Settings::General).to receive(:enable_video_upload).and_return(true)

          sign_in user
          get "/dashboard/sidebar", params: { state: "show" }, xhr: true

          expect(response.body).to include(CGI.escapeHTML("Analytics for #{organization.name}"), "Upload a video")
          html = Nokogiri::HTML(response.body)
          org_menu = html.at_css("details.dashboard-sidebar-orgs[data-sidebar-org-menu]")
          expect(org_menu).to be_present
          expect(org_menu.at_css("summary").text).to include("Org Analytics")
          expect(org_menu.css("a").map { |a| a.attr("href") }).to contain_exactly(
            "/dashboard/analytics/org/#{organization.id}",
            "/dashboard/analytics/org/#{org_two.id}",
          )
        end
      end

      it "renders mobile actions dropdown with proper counts", :aggregate_failures do
        create(
          :organization_membership,
          type_of_user: :admin,
          organization: organization,
          user: user,
        )
        create(:article, user: user)
        user.reload.update!(
          agent_sessions_count: 5,
          following_orgs_count: 3,
          following_users_count: 2,
        )

        Timecop.freeze(Time.current) do
          user.update!(created_at: 3.weeks.ago)
          allow(Settings::General).to receive(:enable_video_upload).and_return(true)

          sign_in user
          get "/dashboard/sidebar", params: { state: "show", type_of: "mobile" }, xhr: true

          expect(response).to have_http_status(:ok)
          expect(response.body).to include('id="mobile_nav_dashboard"')
          expect(response.body).to include("Posts (1)")
          expect(response.body).to include("Series")
          expect(response.body).to include("Following orgs (3)")
          expect(response.body).to include("Following users (2)")
          expect(response.body).to include("Agent Sessions (5)")
          expect(response.body).to include(CGI.escapeHTML(organization.name))
          expect(response.body).to include("Upload a video")
        end
      end

      it "marks the correct option as selected in mobile actions dropdown based on state", :aggregate_failures do
        sign_in user

        get "/dashboard/sidebar", params: { state: "analytics", type_of: "mobile" }, xhr: true
        html = Nokogiri::HTML(response.body)
        expect(html.at_css("option[value='#{dashboard_analytics_path}'][selected]")).to be_present

        get "/dashboard/sidebar", params: { state: "series", type_of: "mobile" }, xhr: true
        html = Nokogiri::HTML(response.body)
        expect(html.at_css("option[value='#{dashboard_series_path}'][selected]")).to be_present

        get "/dashboard/sidebar", params: { state: "agent_sessions", type_of: "mobile" }, xhr: true
        html = Nokogiri::HTML(response.body)
        expect(html.at_css("option[value='#{agent_sessions_path}'][selected]")).to be_present
      end
    end

    context "when logged in as a super admin" do
      it "renders the specified user's articles" do
        article
        second_user.add_role(:super_admin)
        sign_in second_user
        get "/dashboard/#{user.username}"
        expect(response.body).to include(CGI.escapeHTML(article.title))
      end
    end
  end

  describe "GET /dashboard for spam-flagged and suspended accounts" do
    let_it_be(:article, refind: true) { create(:article, user: user) }
    let_it_be(:unpublished_article, refind: true) { create(:article, user: user, published: false) }

    let(:notice_selector) { "[data-testid='suspended-account-notice']" }
    let(:write_action_hrefs) do
      ["#{article.path}/edit", "#{article.path}/manage", "#{unpublished_article.path}/edit"]
    end

    %i[spam suspended].each do |role|
      context "when the user has the #{role} role" do
        before do
          user.add_role(role)
          sign_in user
        end

        it "renders a read-only dashboard, title links, appeal banner, and sidebars even when posts are archived",
           :aggregate_failures do
          get dashboard_path

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(CGI.escapeHTML(article.title), CGI.escapeHTML(unpublished_article.title))

          page = Nokogiri::HTML(response.body)
          notice = page.at_css(notice_selector)
          expect(notice["data-account-status"]).to eq(role.to_s)
          expect(notice.at_css("a[href='#{appeal_path}']")).to be_present
          write_action_hrefs.each { |href| expect(page.at_css("a[href='#{href}']")).to be_nil }
          expect(page.at_css("form.js-archive-toggle")).to be_nil
          expect(page.at_css("a[href='#{article.path}/stats']")).to be_present

          title_hrefs = page.css(".dashboard-story__title h3 a").pluck("href")
          if role == :spam
            expect(title_hrefs).to contain_exactly("#{article.path}/stats", "#{unpublished_article.path}/stats")
            get title_hrefs.first
            expect(response).to have_http_status(:ok)
          else
            expect(title_hrefs).to contain_exactly(article.current_state_path, unpublished_article.current_state_path)
          end

          [dashboard_following_tags_path, dashboard_following_users_path, dashboard_hidden_tags_path].each do |path|
            get path

            expect(response).to have_http_status(:ok)
            expect(Nokogiri::HTML(response.body).at_css("#{notice_selector} a[href='#{appeal_path}']")).to be_present
          end

          get appeal_path
          expect(response).to have_http_status(:ok)

          user.update_columns(created_at: 3.weeks.ago)
          allow(Settings::General).to receive(:enable_video_upload).and_return(true)

          get "/dashboard/sidebar", params: { state: "show" }
          expect(response).to have_http_status(:ok)
          expect(response.body).to include(dashboard_following_tags_path)
          expect(response.body).not_to include(new_video_path)

          get "/dashboard/sidebar", params: { type_of: "mobile", state: "show" }
          expect(response).to have_http_status(:ok)
          expect(response.body).to include("/dashboard/following_tags")
          expect(response.body).not_to include(new_video_path)

          article.update_columns(archived: true)
          unpublished_article.update_columns(archived: true)

          get dashboard_path
          expect(response).to have_http_status(:ok)
          expect(Nokogiri::HTML(response.body).at_css("main#main-content a[href='/new']")).to be_nil
        end

        it "still forbids creating, editing and deleting posts", :aggregate_failures do
          get "/new"
          expect(response).to have_http_status(:forbidden)

          get "#{article.path}/edit"
          expect(response).to have_http_status(:forbidden)

          get "#{article.path}/manage"
          expect(response).to have_http_status(:forbidden)

          get "#{article.path}/delete_confirm"
          expect(response).to have_http_status(:forbidden)

          expect { delete article_path(article.id) }.not_to change(Article, :count)
          expect(response).to have_http_status(:forbidden)

          expect do
            post articles_path, params: { article: { title: "New", body_markdown: "Hello", published: true } }
          end.not_to change(Article, :count)
          expect(response).to have_http_status(:forbidden)
        end
      end
    end

    context "when a spam-flagged user has no posts" do
      it "redirects to following tags (not a 404) where the appeal banner is shown", :aggregate_failures do
        second_user.add_role(:spam)
        sign_in second_user

        get dashboard_path
        expect(response).to redirect_to(dashboard_following_tags_path)

        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(Nokogiri::HTML(response.body).at_css("#{notice_selector}[data-account-status='spam']")).to be_present
      end
    end

    context "when the user is in good standing" do
      before { sign_in user }

      it "keeps write actions and shows no banner", :aggregate_failures do
        get dashboard_path

        page = Nokogiri::HTML(response.body)
        expect(page.at_css(notice_selector)).to be_nil
        expect(page.at_css("a[href='#{article.path}/edit'][data-no-instant]")).to be_present
        expect(page.css("a[href='#{unpublished_article.path}/edit'][data-no-instant]").size).to eq(2)
        expect(page.at_css("a[href='#{article.path}/manage']")).to be_present
        expect(page.at_css("form.js-archive-toggle")).to be_present
      end
    end
  end

  describe "GET /dashboard/organization" do
    context "when not logged in" do
      it "redirects to /enter" do
        get "/dashboard/organization"
        expect(response).to redirect_to("/magic_links/new")
      end
    end

    context "when logged in" do
      it "does not render the delete button for other org member's drafts" do
        create(:organization_membership, user: user, organization: organization, type_of_user: "member")
        create(:organization_membership, user: second_user, organization: organization, type_of_user: "admin")
        unpublished_article.update(organization_id: organization.id)
        sign_in second_user
        get "/dashboard/organization/#{organization.id}"
        expect(response.body).not_to include("Delete")
        expect(response.body).to include(ERB::Util.html_escape(unpublished_article.title))
      end

      it "renders org articles, hides archived ones, computes totals in one query, and omits heavy columns",
         :aggregate_failures do
        create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
        create(:article, user: user, organization_id: organization.id,
                         public_reactions_count: 15, comments_count: 5, page_views_count: 400)
        create(:article, user: second_user, organization_id: organization.id, archived: true,
                         public_reactions_count: 7, comments_count: 2, page_views_count: 150)
        sign_in user

        article_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          article_queries << sql if sql.include?('FROM "articles"') && payload[:name] != "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/dashboard/organization/#{organization.id}"
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("crayons-logo")
        expect(Nokogiri::HTML(response.body).css(".story-archived.hidden")).to be_present
        expect(article_queries.grep(/SUM\(/i)).to be_empty
        expect(response.body).to include(%(data-dashboard-url="/dashboard/organization/#{organization.id}.json"))

        page_query = article_queries.detect { |sql| sql.include?("ORDER BY") && sql.include?("LIMIT") }
        expect(page_query).to be_present
        expect(page_query).not_to include('"articles".*')
        expect(page_query).to include('"articles"."title"')
        loaded_keys = assigns(:articles).first.attributes.keys
        DashboardsController::UNRENDERED_ARTICLE_COLUMNS.each do |column|
          expect(page_query).not_to include("\"articles\".\"#{column}\"")
          expect(loaded_keys).not_to include(column)
        end

        article_queries.clear
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/dashboard/organization/#{organization.id}.json"
        end
        expect(response.parsed_body["summary"]).to eq("reactions" => 22, "comments" => 7, "views" => 550)
        expect(response.parsed_body.dig("counts", "posts")).to eq(1)
        expect(article_queries.grep(/SUM\(/i).size).to eq(1)
      end
    end

    context "when logged in but not member of org" do
      it "renders unauthorized" do
        sign_in user
        expect do
          get "/dashboard/organization/#{organization.id}"
        end.to raise_error(Pundit::NotAuthorizedError)
      end
    end
  end

  describe "GET /dashboard/following" do
    context "when not logged in" do
      it "redirects to /enter" do
        get "/dashboard/following"
        expect(response).to redirect_to("/magic_links/new")
      end
    end

    describe "followed users section" do
      it "lists followed users without issuing a redundant EXISTS query or raw created_at index scan",
         :aggregate_failures do
        sign_in user
        user.follow second_user
        user.reload

        follows_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          follows_queries << sql if sql.include?('FROM "follows"') && payload[:name] != "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/dashboard/following_users"
        end

        expect(response.body).to include CGI.escapeHTML(second_user.name)
        expect(follows_queries.grep(/SELECT 1 AS one FROM "follows"/)).to be_empty
        expect(follows_queries.size).to eq(1)
        expect(follows_queries.first).to include("(follows.created_at + INTERVAL '0 seconds') DESC")
      end
    end

    context "when dealing with tags" do
      let(:first_followed_tag) { create(:tag, name: "tagone") }
      let(:antifollowed_tag) { create(:tag, name: "tagtwo") }
      let(:second_followed_tag) { create(:tag, name: "tagthree") }

      before do
        sign_in user
        first_followed = user.follow(first_followed_tag)
        first_followed.update explicit_points: 5

        antifollowed = user.follow(antifollowed_tag)
        antifollowed.update explicit_points: -5

        second_followed = user.follow(second_followed_tag)
        second_followed.update explicit_points: 0
        user.reload
      end

      it "lists followed tags on following_tags and hidden tags on hidden_tags", :aggregate_failures do
        follows_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          follows_queries << sql if sql.include?('FROM "follows"') && payload[:name] != "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/dashboard/following_tags"
        end

        expect(response.body).to include first_followed_tag.name
        expect(response.body).to include second_followed_tag.name
        expect(response.body).not_to include antifollowed_tag.name
        expect(follows_queries.grep(/SELECT 1 AS one FROM "follows"/)).to be_empty
        expect(follows_queries.size).to eq(1)
        expect(follows_queries.first).to include('"follows"."points" DESC')

        follows_queries.clear
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/dashboard/hidden_tags"
        end

        expect(response.body).not_to include first_followed_tag.name
        expect(response.body).not_to include second_followed_tag.name
        expect(response.body).to include antifollowed_tag.name
        expect(follows_queries.grep(/SELECT 1 AS one FROM "follows"/)).to be_empty
        expect(follows_queries.size).to eq(1)
        expect(follows_queries.first).to include('"follows"."explicit_points" DESC')
      end
    end

    describe "followed organizations section" do
      it "lists followed organizations" do
        sign_in user
        user.follow organization
        user.reload
        get "/dashboard/following_organizations"

        expect(response.body).to include CGI.escapeHTML(organization.name)
      end
    end

    describe "followed podcasts section" do
      let(:podcast) { create(:podcast) }

      it "lists followed podcasts" do
        sign_in user
        user.follow podcast
        user.reload
        get "/dashboard/following_podcasts"

        expect(response.body).to include podcast.name
      end
    end
  end

  describe "GET /dashboard/user_followers" do
    context "when not logged in" do
      it "redirects to /enter" do
        get "/dashboard/user_followers"
        expect(response).to redirect_to("/magic_links/new")
      end
    end

    context "when logged in" do
      let(:spam_user) { create(:user, :spam) }
      let(:suspended_user) { create(:user, :suspended) }
      let(:blocked_user) { create(:user) }

      before do
        second_user.follow user
        spam_user.follow user
        suspended_user.follow user
        create(:follow, follower: blocked_user, followable: user, blocked: true)
        sign_in user
      end

      it "only includes good standing users as followers without a redundant EXISTS query", :aggregate_failures do
        follows_queries = []
        callback = lambda do |*, payload|
          sql = payload[:sql]
          follows_queries << sql if sql.include?('FROM "follows"') && payload[:name] != "SCHEMA"
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/dashboard/user_followers"
        end

        expect(response.body).to include CGI.escapeHTML(second_user.name)
        expect(response.body).not_to include CGI.escapeHTML(spam_user.name)
        expect(response.body).not_to include CGI.escapeHTML(suspended_user.name)
        expect(response.body).not_to include CGI.escapeHTML(blocked_user.name)
        expect(follows_queries.grep(/SELECT 1 AS one FROM "follows"/)).to be_empty
        expect(follows_queries.size).to eq(1)
        expect(follows_queries.first).to match(/"follows"\."blocked" = (FALSE|\$\d+)/)
      end
    end
  end

  describe "GET /dashboard/analytics" do
    context "when not logged in" do
      it "raises unauthorized" do
        get "/dashboard/analytics"
        expect(response).to redirect_to("/magic_links/new")
      end
    end

    context "when user is signed in" do
      it "shows page properly and contains back to dashboard button", :aggregate_failures do
        sign_in user
        get "/dashboard/analytics"
        expect(response.body).to include("Analytics")
        within "nav" do
          expect(page).to have_link(href: "/dashboard")
        end
      end
    end

    context "when user is an org admin or member" do
      it "shows page properly for admin and member roles and consolidates orgs into the switcher menu",
         :aggregate_failures do
        other_org = create(:organization, name: "AI Pulse")
        membership = create(:organization_membership, user: user, organization: organization, type_of_user: "admin")
        create(:organization_membership, user: user, organization: other_org)

        sign_in user
        get "/dashboard/analytics/org/#{organization.id}"
        expect(response.body).to include("Analytics")

        membership.update!(type_of_user: "member")
        get "/dashboard/analytics/org/#{organization.id}"
        expect(response.body).to include("Analytics")

        html = Nokogiri::HTML(response.body)
        org_menu = html.at_css("details.analytics-org-menu[data-analytics-org-menu]")
        expect(org_menu).to be_present
        expect(org_menu.at_css("summary.is-active").text).to include(organization.name)
        active_link = org_menu.at_css('a[aria-current="page"]')
        expect(active_link["data-organization-id"]).to eq(organization.id.to_s)
      end
    end
  end

  describe "GET /dashboard/feed_imports" do
    context "when not logged in" do
      it "redirects to /enter" do
        get "/dashboard/feed_imports"
        expect(response).to redirect_to("/magic_links/new")
      end
    end

    context "when logged in" do
      before do
        sign_in user
      end

      it "renders empty state, active feed sources, and health warnings for degraded or failing sources",
         :aggregate_failures do
        get "/dashboard/feed_imports"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Add a Feed Source", "Publishing from RSS")

        allow(Feeds::ValidateUrl).to receive(:call).and_return(true)
        source = create(:feed_source, user: user, name: "My Blog", feed_url: "https://example.com/feed.xml")

        get "/dashboard/feed_imports"
        expect(response.body).to include("My Blog", "Your Feed Sources", "Edit", "No import history yet")

        source.update!(status: :degraded)
        get "/dashboard/feed_imports"
        expect(response.body).to include("recent failures")

        source.update!(status: :failing)
        get "/dashboard/feed_imports"
        expect(response.body).to include("failing consistently")
      end

      it "shows skipped count in summary and collapsible skipped items on first-time logs", :aggregate_failures do
        allow(Feeds::ValidateUrl).to receive(:call).and_return(true)
        source = create(:feed_source, user: user, feed_url: "https://example.com/feed.xml")
        log = create(:feed_import_log, user: user, feed_source: source,
                                       items_imported: 0, items_skipped: 5)

        get "/dashboard/feed_imports"
        expect(response.body).to include("5")

        log.update!(items_imported: 1, items_skipped: 3)
        create(:feed_import_item, :imported, import_log: log, article: article, feed_item_title: "My New Article")
        create_list(:feed_import_item, 3, :skipped, import_log: log)

        get "/dashboard/feed_imports"
        expect(response.body).to include("Completed", "My New Article", "Show 3 skipped duplicates")
      end
    end
  end

  describe "GET /dashboard/subscriptions" do
    let_it_be(:author, refind: true) do
      create(:user, :restricted_liquid_tag, resource: LiquidTags::UserSubscriptionTag)
    end
    let_it_be(:article_with_user_subscription_tag, refind: true) do
      create(:article, user: author, with_user_subscription_tag: true)
    end
    let(:params) do
      { source_type: article_with_user_subscription_tag.class.name, source_id: article_with_user_subscription_tag.id }
    end

    before do
      sign_in author
    end

    it "renders subscriptions with page heading, subscriber links, and no pagination for a single page",
       :aggregate_failures do
      user_subscription = create(:user_subscription,
                                 subscriber: second_user,
                                 subscriber_email: second_user.email,
                                 author: article_with_user_subscription_tag.user,
                                 user_subscription_sourceable: article_with_user_subscription_tag)

      get "/dashboard/subscriptions", params: params
      expect(response.body).to include(user_subscription.subscriber_email)
      expect(response.body).not_to include("pagination")

      html = Nokogiri::HTML(response.body)
      heading = html.at_css("h1.crayons-title")
      expect(heading.text.strip).to eq(I18n.t("views.dashboard.subscriptions.heading"))

      profile_link = html.at_css("td.fw-medium a")
      expect(profile_link[:href]).to eq(user_profile_path(second_user.username))
      expect(profile_link.text.strip).to eq(second_user.name)
      expect(profile_link.attributes.keys).to eq(["href"])

      mailto_link = html.at_css("a[href^='mailto:']")
      expect(mailto_link[:href]).to eq("mailto:#{user_subscription.subscriber_email}")
    end

    it "displays a message if no subscriptions are found" do
      get "/dashboard/subscriptions", params: params
      expect(response.body).to include(CGI.escapeHTML("You don't have any subscribers for this"))
    end

    it "raises unauthorized when trying to access a source the user doesn't own" do
      unauthorized_article = create(:article, user: second_user)
      unauthorized_article_params = { source_type: unauthorized_article.class.name, source_id: unauthorized_article.id }

      expect do
        get "/dashboard/subscriptions", params: unauthorized_article_params
      end.to raise_error(Pundit::NotAuthorizedError)
    end

    it "raises an error for disallowed source_types or when the source can't be found", :aggregate_failures do
      expect do
        get "/dashboard/subscriptions", params: { source_type: "Comment", source_id: 1 }
      end.to raise_error(ActiveRecord::RecordNotFound)

      expect do
        get "/dashboard/subscriptions", params: { source_type: "Article", source_id: 0 }
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "renders pagination if minimum amount of subscriptions" do
      allow(UserSubscription).to receive(:max_per_page).and_return(2)
      now = Time.current
      records = Array.new(3) do |i|
        {
          author_id: author.id,
          subscriber_id: second_user.id,
          subscriber_email: "subscriber-#{i}@example.com",
          user_subscription_sourceable_type: article_with_user_subscription_tag.class.name,
          user_subscription_sourceable_id: article_with_user_subscription_tag.id,
          created_at: now,
          updated_at: now
        }
      end
      UserSubscription.insert_all!(records)

      get "/dashboard/subscriptions", params: params
      expect(response.body).to include "pagination"
    end
  end

  describe "GET /dashboard/gems" do
    context "when gems are turned off" do
      it "returns not found" do
        sign_in user
        get dashboard_gems_path
        expect(response).to have_http_status(:not_found)
      end
    end

    context "when gems are turned on" do
      before do
        FeatureFlag.add(:community_favorites)
        FeatureFlag.enable(:community_favorites)
        sign_in user
      end

      after { FeatureFlag.remove(:community_favorites) }

      it "shows earned, received, and given gems across sections", :aggregate_failures do
        second_user.add_role(:community_leader_level_1)
        user.update_columns(earned_favorites_count: 2)
        received = create(:article, user: user, title: "My Gemmed Post")
        received.update_columns(favorited_by_user_id: second_user.id, favorited_at: 1.hour.ago)
        given = create(:article, user: second_user, title: "Post I Gemmed")
        given.update_columns(favorited_by_user_id: user.id, favorited_at: 1.hour.ago)

        get dashboard_gems_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("views.dashboard.gems.balance.earned", count: 2))
        expect(response.body).to include("My Gemmed Post")
        expect(response.body).to include(
          I18n.t("views.leadership.cards.picked_by_user", username: second_user.username),
        )
        expect(response.body).not_to include("Post I Gemmed")

        get dashboard_gems_path(section: "given")

        expect(response.body).to include("Post I Gemmed")
        expect(response.body).to include(I18n.t("views.leadership.cards.picked_by_you"))
        expect(response.body).not_to include("My Gemmed Post")
      end

      it "explains when nothing has been gemmed yet" do
        get dashboard_gems_path

        expect(response.body).to include(I18n.t("views.dashboard.gems.sections.received_empty"))
      end
    end
  end
end
