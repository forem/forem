require "rails_helper"

RSpec.describe "Using the dashboard", :js do
  let(:user) { create(:user, :without_profile, profile_image: nil) }
  let(:article) { create(:article, user: user, title: "Using Ruby", with_tags: false, with_main_image: false) }

  before do
    sign_in user
  end

  def create_post(**attrs)
    create(:article, user: user, with_tags: false, with_main_image: false, **attrs)
  end

  def request_count(path)
    page.evaluate_script(<<~JS)
      performance.getEntriesByType("resource").filter(
        ({name}) => new URL(name).pathname === "#{path}"
      ).length
    JS
  end

  def fail_next_fetch(path)
    page.execute_script(<<~JS)
      const failure = new Promise(resolve => {
        window.failDashboardRequest = () => resolve(new Response('{}', { status: 503 }));
      });
      const original = window.fetch;
      window.fetch = function(url, ...args) {
        if (new URL(url, location.href).pathname === "#{path}") {
          window.fetch = original;
          return failure;
        }
        return original.call(this, url, ...args);
      };
    JS
  end

  it "loads all counts once, compares published posts and leaves the list order alone", :aggregate_failures do
    article.update_columns(page_views_count: 375)
    create_post(title: "Advanced Ruby", page_views_count: 750)
    create_post(title: "Unpublished", published: false)
    create(:follow, follower: user, followable: create(:tag))
    visit dashboard_path

    expect(page).to have_css('.dashboard-nav [data-dashboard-count="posts"]', text: "3")
    expect(page).to have_css('.dashboard-nav [data-dashboard-count="following_tags"]', text: "1")
    expect(page).to have_css('#mobile_nav_dashboard option[value="/dashboard"]', text: "Posts (3)", visible: :all)
    expect(page).to have_css('[data-dashboard-total="views"]', text: "1,125")
    expect(request_count("/dashboard.json")).to eq(1)
    expect(request_count("/dashboard/sidebar")).to eq(0)

    titles = page.all(".dashboard-story h3").map(&:text)
    card = find('[data-metric="views"]')
    expect(card).to have_css(".dashboard-metric__bars span", count: 2, visible: :all)
    card.click
    expect(page).to have_css('main[data-compare="views"] [data-metric="views"][aria-pressed="true"]')
    expect(page.all(".dashboard-story h3").map(&:text)).to eq(titles)
    card.click
    expect(page).to have_no_css("[data-dashboard-comparison]")
    expect(request_count("/dashboard.json")).to eq(1)
  end

  it "keeps the posts usable during a counts failure and recovers without replacing them", :aggregate_failures do
    article
    status = create_post(type_of: "status", body_markdown: "", main_image: nil, comments_count: 7)
    page.current_window.resize_to(390, 844)
    visit dashboard_path
    expect(page).to have_css('.dashboard-summary[aria-busy="false"]')
    fail_next_fetch("/dashboard.json")
    find('.dashboard-toolbar__link[href*="state=status"]').click
    expect(page).to have_link(href: status.current_state_path)
    expect(page).to have_css('.dashboard-summary[aria-busy="true"]')
    story_position = "document.querySelector('.dashboard-story').getBoundingClientRect().top + window.scrollY"
    original_top = page.evaluate_script(story_position)
    totals = "Array.from(document.querySelectorAll('[data-dashboard-total]'), el => [el.offsetLeft, el.offsetWidth])"
    reserved_space = page.evaluate_script(totals)
    fill_in "dashboard-search", with: "still typing"
    page.execute_script("window.failDashboardRequest()")
    expect(page).to have_css("[data-dashboard-error]")
    expect(page.evaluate_script(story_position)).to be_within(1).of(original_top)
    find("[data-dashboard-retry]").click
    expect(page).to have_css('[data-dashboard-total="comments"]', text: "7")
    expect(page).to have_no_css("[data-dashboard-error]")
    expect(page).to have_field("dashboard-search", with: "still typing")
    expect(page.evaluate_script(story_position)).to be_within(1).of(original_top)
    expect(page.evaluate_script(totals)).to eq(reserved_space)
  ensure
    page.current_window.resize_to(1440, 1000)
  end

  it "keeps the query and article scope while sorting, including after going back", :aggregate_failures do
    create_post(title: "First archive", archived: true, page_views_count: 610, created_at: 1.week.ago)
    create_post(title: "Second archive", archived: true, page_views_count: 260)
    create_post(title: "Another topic", archived: true)
    article
    visit dashboard_path(filter: "archived")
    fill_in "dashboard-search", with: "archive"
    find_by_id("dashboard-search").send_keys(:enter)
    expect(page).to have_css(".dashboard-story", count: 2)
    expect(page).to have_no_text("Another topic")
    find('#dashboard_sort option[value="views-desc"]', visible: :all).select_option
    expect(page).to have_css(".dashboard-toolbar + .dashboard-story h3", text: "First archive")
    expect(page).to have_field("dashboard-search", with: "archive")
    expect(page).to have_current_path(/sort=views-desc/)
    expect(page).to have_current_path(/filter=archived/)
    click_on "Following tags", match: :first
    expect(page).to have_current_path(dashboard_following_tags_path)
    page.go_back
    expect(page).to have_css('.dashboard-summary[aria-busy="false"]')
    expect(page).to have_css(".dashboard-story", count: 2)
  end

  it "supports keyboard dismissal, archiving, and unarchiving from the same action menu", :aggregate_failures do
    article
    visit dashboard_path
    trigger = "#ellipsis-menu-trigger-#{article.id}"
    find(trigger).click
    expect(page).to have_css("a:focus", text: "Stats")
    page.driver.browser.keyboard.type(:escape)
    expect(page).to have_css("#{trigger}:focus")
    find(trigger).click
    click_on "Archive post"
    expect(page).to have_no_css(trigger)
    expect(article.reload).to be_archived
    click_on "Show archived"
    find(trigger).click
    click_on "Unarchive post"
    expect(page).to have_no_css(trigger)
    expect(article.reload).not_to be_archived
    expect(page).to have_current_path(/filter=archived/)
  end

  it "loads the coauthor picker only when an organization menu opens and shares the roster", :aggregate_failures do
    org = create(:organization)
    create(:organization_membership, user: user, organization: org, type_of_user: :admin)
    posts = Array.new(2) { create_post(organization: org) }
    visit "/dashboard/organization/#{org.id}"
    expect(page).to have_css('.dashboard-summary[aria-busy="false"]')
    path = organization_members_path(org.username, format: "json")
    expect(request_count(path)).to eq(0)
    posts.each do |post|
      trigger = find("#ellipsis-menu-trigger-#{post.id}")
      trigger.click
      expect(page).to have_field("article_#{post.id}_user_id", with: user.id.to_s)
      expect(page).to have_css("#autoarticle_#{post.id}_co_author_ids_list")
      trigger.click
    end
    expect(request_count(path)).to eq(1)
  end

  it "retries an unavailable author roster without submitting incomplete bylines", :aggregate_failures do
    org = create(:organization)
    create(:organization_membership, user: user, organization: org, type_of_user: :admin)
    post = create_post(organization: org)
    visit "/dashboard/organization/#{org.id}"
    expect(page).to have_css('.dashboard-summary[aria-busy="false"]')
    fail_next_fetch(organization_members_path(org.username, format: "json"))
    find("#ellipsis-menu-trigger-#{post.id}").click
    page.execute_script("window.failDashboardRequest()")
    within(".dashboard-byline") do
      expect(page).to have_button("Save", disabled: true)
      find("[data-coauthors-retry]").click
      expect(page).to have_css("#autoarticle_#{post.id}_co_author_ids_list")
      expect(page).to have_button("Save", disabled: false)
      expect(page).to have_no_css("[data-coauthors-retry]")
    end
  end

  it "updates both navigation controls after hiding and unhiding a tag", :aggregate_failures do
    tag = create(:tag)
    create(:follow, follower: user, followable: tag)
    visit dashboard_following_tags_path
    expect(page).to have_css('.dashboard-nav [data-dashboard-count="following_tags"]', text: "1")
    find(".dropdown-trigger").click
    find(".hide-button").click
    expect(page).to have_no_css(".dashboard-tag")
    expect(page).to have_css("[data-dashboard-empty]")
    expect(page).to have_css('.dashboard-nav [data-dashboard-count="following_tags"]', text: "0")
    expect(page).to have_css('.dashboard-nav [data-dashboard-count="hidden_tags"]', text: "1")
    expect(page).to have_css('#mobile_nav_dashboard option[value="/dashboard/hidden_tags"]',
                             text: "Hidden tags (1)", visible: :all)
    click_on "Hidden tags", match: :first
    find(".unhide-button").click
    expect(page).to have_css("[data-dashboard-empty]")
    expect(page).to have_css('.dashboard-nav [data-dashboard-count="hidden_tags"]', text: "0")
  end

  it "fits long titles, large counts and complete icon paths at every layout breakpoint", :aggregate_failures do
    article.update_columns(title: "Ruby" * 44, page_views_count: 2_111_111_111,
                           comments_count: 1_777_777_777, public_reactions_count: 1_888_888_888,
                           user_subscriptions_count: 2_222_222)
    visit dashboard_path

    expect(page).to have_css('[data-dashboard-total="views"][title="2,111,111,111"]')
    expect(page).to have_css('[data-stat="views"] [aria-hidden="true"]', text: "2.11B")
    expect(page).to have_css('[data-stat="views"] .screen-reader-only', text: "2,111,111,111", visible: :all)
    expect(page).to have_css(".dashboard-story h3 a[title]", text: "Ruby" * 44)
    expect(page).to have_css(".dashboard-story [data-stat] svg", count: 3)

    [320, 390, 768, 1024, 1440].each do |width|
      page.current_window.resize_to(width, 940)
      expect(page.evaluate_script("document.body.scrollWidth")).to be <= width
      expect(page.evaluate_script(<<~JS)).to be_empty
        Array.from(document.querySelectorAll('.dashboard-story svg, .dashboard-metric svg')).filter(icon => {
          if (!icon.clientWidth) return false;
          const bounds = icon.getBBox();
          const view = icon.viewBox.baseVal;
          return bounds.x + bounds.width > (view.width || icon.clientWidth) + 0.1 ||
            bounds.y + bounds.height > (view.height || icon.clientHeight) + 0.1;
        }).map(icon => icon.parentElement.outerHTML)
      JS
      expect(page.evaluate_script(<<~JS)).to be_empty
        Array.from(document.querySelectorAll('.dashboard-story, [data-stat], [data-dashboard-total]'))
          .filter(el => el.scrollWidth > el.clientWidth + 1)
          .map(el => el.outerHTML)
      JS
    end
  ensure
    page.current_window.resize_to(1440, 1000)
  end

  it "keeps the controls reachable on small screens and switches sections using the mobile menu",
     :aggregate_failures do
    create_post(title: "A very long title " * 5, page_views_count: 10_000_000)
    create_post(archived: true)
    page.current_window.resize_to(320, 780)
    visit dashboard_path
    expect(page).to have_css('.dashboard-summary[aria-busy="false"]')
    expect(page).to have_css("#dashboard-search")
    expect(page).to have_css("#dashboard_sort")
    expect(page.evaluate_script("document.body.scrollWidth")).to be <= 320
    fail_next_fetch("/dashboard/sidebar.json")
    find('#mobile_nav_dashboard option[value="/dashboard/following_users"]', visible: :all).select_option
    expect(page).to have_current_path(dashboard_following_users_path)
    expect(page).to have_css("[data-dashboard-empty]")
    position = "document.querySelector('[data-dashboard-empty]').getBoundingClientRect().top + scrollY"
    original_top = page.evaluate_script(position)
    page.execute_script("window.failDashboardRequest()")
    expect(page).to have_button("Retry counts")
    expect(page.evaluate_script(position)).to be_within(1).of(original_top)
    expect(page.evaluate_script("document.body.scrollWidth")).to be <= 320
    click_on "Retry counts"
    expect(page).to have_no_css("[data-dashboard-error]")
    expect(page).to have_css("#mobile_nav_dashboard option:checked", text: "Following users (0)", visible: :all)
    expect(page.evaluate_script(position)).to be_within(1).of(original_top)
  ensure
    page.current_window.resize_to(1440, 1000)
  end
end
