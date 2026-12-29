require "rails_helper"

RSpec.describe "Dashboard and post analytics", :js do
  let(:user) { create(:user, :without_profile, profile_image: nil, registered_at: 3.years.ago) }
  let(:article) { create(:article, user: user, with_tags: false, with_main_image: false) }

  before do
    article
    sign_in user
  end

  def fail_next_request(endpoint)
    page.execute_script(<<~JS)
      const failure = new Promise(resolve => {
        window.failAnalyticsRequest = () => resolve(new Response('{}', { status: 503 }));
      });
      const originalFetch = window.fetch;
      window.fetch = function(url, ...args) {
        if (String(url).startsWith('/api/analytics/#{endpoint}')) {
          window.fetch = originalFetch;
          return failure;
        }
        return originalFetch.call(this, url, ...args);
      };
    JS
  end

  it "shares one ApexCharts runtime and retries personal, organization, and article analytics in one session",
     :aggregate_failures do
    curator = create(:user, :without_profile, profile_image: nil)
    article.update_columns(favorited_by_user_id: curator.id, favorited_at: Time.current)
    create_list(:comment, 2, user: curator, commentable: article, score: 1)

    page.current_window.resize_to(390, 900)
    visit dashboard_analytics_path
    expect(page).to have_css(".dashboard-heatmap[aria-busy='false'] #dashboard-heatmap .apexcharts-canvas")
    expect(page).to have_css("#readers-chart .apexcharts-canvas")
    expect(page).to have_css("#reactions-chart .apexcharts-canvas")
    expect(page).to have_css('script[data-apex-charts-runtime-bundle="true"]', count: 1, visible: :all)
    expect(page).to have_css('.summary-stats[aria-busy="false"]')
    expect(page).to have_css('details[data-chart-table-for="readers-chart"]:not([open])')
    expect(page).to have_css('details[data-chart-table-for="reactions-chart"]:not([open])')
    expect(page).to have_css('details[data-chart-table-for="comments-chart"]:not([open])')
    expect(page).to have_css('details[data-chart-table-for="followers-chart"]:not([open])')
    expect(page).to have_css('#readers-chart svg.apexcharts-svg[aria-describedby="readers-chart-table-summary"]')
    expect(find("#readers-chart svg.apexcharts-svg")["aria-label"]).to include("Readers")
    page.execute_script(
      "document.querySelector('#readers-chart svg.apexcharts-svg').dataset.beforeToggle = 'true'",
    )
    find_by_id("readers-chart-table-summary").click
    expect(page).to have_css("#readers-chart-table tbody tr")
    expect(page.evaluate_script(<<~JS)).to eq("auto")
      getComputedStyle(
        document.querySelector('details[data-chart-table-for="readers-chart"] .analytics-chart-table__scroll')
      ).overflowX
    JS
    expect(page.evaluate_script("document.body.scrollWidth")).to be <= 390
    find_by_id("readers-chart-table-summary").click
    find_by_id("reactions-chart-table-summary").click
    expect(page).to have_css("#reactions-chart-table tbody tr")
    expect(page.evaluate_script(<<~JS)).to be(true)
      (() => {
        const region = document.querySelector(
          'details[data-chart-table-for="reactions-chart"] .analytics-chart-table__scroll'
        );
        return getComputedStyle(region).overflowX === 'auto' && region.scrollWidth > region.clientWidth;
      })()
    JS
    expect(page.evaluate_script("document.body.scrollWidth")).to be <= 390
    find_by_id("reactions-chart-table-summary").click
    expect(page).to have_css("[data-heatmap-date]")
    expect(page.evaluate_script("typeof window.Forem?.ApexCharts")).to eq("function")

    within("#top-contributors-container") do
      expect(page).to have_text(/1 gem\b/)
      expect(page).to have_text(/2 comments\b/)
    end

    audience_position = "document.querySelector('.analytics-audience-header').getBoundingClientRect().top + scrollY"
    original_top = page.evaluate_script(audience_position)
    expect(page.evaluate_script(<<~JS)).to be(true)
      (() => {
        const plot = document.querySelector('.dashboard-heatmap__plot');
        const bounds = plot.getBoundingClientRect();
        const labels = Array.from(plot.querySelectorAll('.apexcharts-xaxis-label'));
        return plot.scrollWidth <= plot.clientWidth + 1 && labels.length > 0 && labels.every(label => {
          const rect = label.getBoundingClientRect();
          return !rect.width || (rect.left >= bounds.left && rect.right <= bounds.right);
        });
      })()
    JS
    fail_next_request("heatmap")
    year = Date.current.prev_year.year.to_s
    find("[data-heatmap-year]").select(year)
    expect(page).to have_css(".dashboard-heatmap[aria-busy='true']")
    expect(page.evaluate_script(audience_position)).to be_within(1).of(original_top)
    page.execute_script("window.failAnalyticsRequest()")
    expect(page).to have_css("[data-heatmap-error]")
    expect(page.evaluate_script(audience_position)).to be_within(1).of(original_top)
    expect(page).to have_css("#readers-chart .apexcharts-canvas")
    find("[data-heatmap-retry]").click

    expect(page).to have_css(".dashboard-heatmap[aria-busy='false'] #dashboard-heatmap .apexcharts-canvas")
    expect(page).to have_css("[data-heatmap-subtitle]", text: year)
    expect(page).to have_no_css("[data-heatmap-error]")
    expect(page).to have_css('#readers-chart svg.apexcharts-svg[data-before-toggle="true"]')
    expect(page.evaluate_script(audience_position)).to be_within(1).of(original_top)
    expect(page.evaluate_script("document.body.scrollWidth")).to be <= 390

    page.current_window.resize_to(390, 844)
    fail_next_request("dashboard")
    find_by_id("month-button").click
    expect(page).to have_css('.summary-stats[aria-busy="true"]')
    page.execute_script("document.querySelector('#reactions-chart').scrollIntoView({block: 'center'})")
    scroll_position = page.evaluate_script("window.scrollY")
    breakdown_height = "document.querySelector('.analytics-breakdowns').offsetHeight"
    reserved_height = page.evaluate_script(breakdown_height)

    page.execute_script("window.failAnalyticsRequest()")
    expect(page).to have_css("[data-analytics-error]")
    expect(page.evaluate_script("window.scrollY")).to be_within(1).of(scroll_position)
    expect(page.evaluate_script(<<~JS)).to be(true)
      (() => {
        const retry = document.querySelector('[data-analytics-retry]').getBoundingClientRect();
        return retry.top > 0 && retry.bottom <= window.innerHeight;
      })()
    JS

    find("[data-analytics-retry]").click
    expect(page).to have_css('.summary-stats[aria-busy="false"]')
    expect(page).to have_css("#reactions-chart .apexcharts-canvas")
    expect(page.evaluate_script("window.scrollY")).to be_within(1).of(scroll_position)
    expect(page.evaluate_script(breakdown_height)).to eq(reserved_height)

    expect(page).to have_css("#readers-chart svg.apexcharts-svg")
    page.execute_script(
      "document.querySelector('#readers-chart svg.apexcharts-svg').dataset.beforeResize = 'true'",
    )
    page.current_window.resize_to(1440, 1000)
    expect(page).to have_no_css("#readers-chart svg.apexcharts-svg[data-before-resize]")
    expect(page).to have_css(
      '#readers-chart svg.apexcharts-svg[aria-describedby="readers-chart-table-summary"][aria-label*="Readers"]',
    )
    expect(page).to have_css('details[data-chart-table-for="readers-chart"]', count: 1)

    org = create(:organization)
    create(:organization_membership, user: user, organization: org, type_of_user: :admin)
    create(:article, user: user, organization: org, with_tags: false, with_main_image: false)
    visit dashboard_analytics_org_path(org)
    expect(page).to have_no_css(".dashboard-heatmap")
    expect(page).to have_no_css('script[src*="dashboardHeatmap"]', visible: :all)
    retry_period("organization_id", org.id)

    visit "#{article.path}/stats"
    expect(page).to have_no_css(".dashboard-analytics, .dashboard-heatmap")
    expect(page).to have_no_css('link[href*="dashboard_page"]', visible: :all)
    retry_period("article_id", article.id)
    expect(page).to have_css('details[data-chart-table-for="readers-chart"]:not([open])')
    expect(page.evaluate_script(<<~JS)).to be >= 380
      parseFloat(
        getComputedStyle(document.querySelector('#readers-chart').closest('.charts-container')).minHeight
      )
    JS
    expect(page).to have_no_css("#followers-card")
    expect(page).to have_link(article.title, href: article.current_state_path)
  ensure
    page.current_window.resize_to(1440, 1000)
  end

  def retry_period(parameter, id)
    expect(page).to have_css('.summary-stats[aria-busy="false"]')
    expect(page).to have_css("#readers-chart .apexcharts-canvas")
    fail_next_request("dashboard")
    find_by_id("month-button").click
    expect(page).to have_css('.summary-stats[aria-busy="true"]')
    page.execute_script("window.failAnalyticsRequest()")
    expect(page).to have_css("[data-analytics-retry]", count: 1)
    expect(page).to have_no_css(".analytics-loading")
    find("[data-analytics-retry]").click
    expect(page).to have_css('#month-button[aria-current="page"]')
    expect(page).to have_css("#readers-chart .apexcharts-canvas")
    expect(page).to have_no_css("[data-analytics-error]")
    expect(page.evaluate_script(<<~JS)).to eq(id.to_s)
      performance.getEntriesByType("resource")
        .map(({name}) => new URL(name))
        .filter(url => url.pathname === '/api/analytics/dashboard')
        .pop().searchParams.get('#{parameter}')
    JS
  end
end
