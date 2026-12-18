require "rails_helper"

RSpec.describe "Related organization sidebar", :js do
  let(:article) { create(:published_article) }
  let(:organization) { create(:organization) }

  before do
    FeatureFlag.enable(Billboards::RelatedCardSelector::FEATURE_FLAG)
    ArticleOrganizationReference.create!(article: article, organization: organization, source: :mention)
  end

  it "does not push the sidebar down and pull it back up while a paid placement loads", :aggregate_failures do
    browser = page.driver.browser.page
    script = browser.command("Page.addScriptToEvaluateOnNewDocument", source: <<~JS)
      const originalFetch = window.fetch;
      window.fetch = (url, ...args) => {
        const path = new URL(url, location.href).pathname;
        if (path.endsWith('/post_sidebar_secondary')) return Promise.resolve(new Response(''));
        if (!path.endsWith('/post_sidebar')) return originalFetch(url, ...args);
        return new Promise(resolve => {
          window.fillSidebar = () => resolve(new Response(
            '<div data-display-unit data-type-of="partner" style="height:300px">Sponsor</div>'
          ));
        });
      };
    JS
    visit article.path

    expect(page).to have_css(".sidebar-bb--related details", visible: :all)
    expect(page).to have_no_css(".sidebar-bb--related details", wait: 0)
    sidebar = find_by_id("article-show-primary-sticky-nav")
    height = sidebar.evaluate_script("this.offsetHeight")
    page.execute_script("window.fillSidebar()")
    expect(page).to have_css(".bb-shuffle-group details:not([open]) summary .rel-card-frame__collapsed-label")
    expect(sidebar.evaluate_script("this.offsetHeight")).to eq(height)
    sponsor = find(".bb-shuffle-group [data-display-unit]")
    expect(sponsor.evaluate_script("this.offsetHeight")).to eq(300)
    find(".bb-shuffle-group summary").click
    expect(page).to have_css(".bb-shuffle-group details[open]")
    expect(sponsor.evaluate_script("this.offsetHeight")).to eq(300)
    find(".bb-shuffle-group summary").click
    find(".bb-shuffle-group .follow-action-button").click
    expect(page).to have_text("Log in to continue")
    expect(page).to have_css(".bb-shuffle-group details:not([open])")
  ensure
    browser.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script["identifier"]) if script
  end

  it "lets a member follow without opening the card and keeps the same state when expanded", :aggregate_failures do
    reader = create(:user)
    sign_in reader
    visit article.path

    within(".sidebar-bb--related") do
      find("summary").click
      find('.follow-action-button[data-verb="follow"]').click
      expect(page).to have_css("details:not([open])")
      expect(page).to have_button("Following")
      find("summary").click
      expect(page).to have_css("details[open]")
      expect(page).to have_button("Following", count: 1)
      expect(page).to have_link("View page", href: organization.path)
    end

    page.document.synchronize do
      raise Capybara::ExpectationNotMet unless Follow.exists?(follower: reader, followable: organization)
    end
  end
end
