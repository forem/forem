require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Event article feed controls" do
  before_all { RequestStore.clear! }

  around { |example| I18n.with_locale(I18n.locale) { example.run } }

  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:viewer_without_posts, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:challenge, refind: true) do
    create(:event, published: true, type_of: :challenge, allow_articles: true,
                   title: "Spring Build Challenge", start_time: 2.days.ago, end_time: 2.days.from_now)
  end

  let_it_be(:popular_post) do
    create(:article, user: other_author, event: challenge, title: "Popular Challenge Entry",
                     published: true, with_tags: false, with_main_image: false).tap do |article|
      article.update_columns(hotness_score: 500, published_at: 3.days.ago, comments_count: 1)
    end
  end

  let_it_be(:discussed_post) do
    create(:article, user: other_author, event: challenge, title: "Most Discussed Entry",
                     published: true, with_tags: false, with_main_image: false).tap do |article|
      article.update_columns(hotness_score: 50, published_at: 1.day.ago, comments_count: 42)
    end
  end

  let_it_be(:latest_post) do
    create(:article, user: author, event: challenge, title: "Latest Challenge Entry",
                     published: true, with_tags: false, with_main_image: false).tap do |article|
      article.update_columns(hotness_score: 10, published_at: 10.minutes.ago, comments_count: 2)
    end
  end

  def event_feed_path(**params)
    event_path(challenge.event_name_slug, challenge.event_variation_slug, **params)
  end

  def doc
    Nokogiri::HTML(response.body)
  end

  def rendered_titles(document = doc)
    document.css("#event-articles-container.substories .crayons-story__title").map { |el| el.text.strip }
  end

  it "sorts event posts by popular, latest, and most discussed and handles malformed params", :aggregate_failures do
    get event_feed_path
    expect(response).to have_http_status(:ok)
    expect(rendered_titles).to eq([popular_post.title, discussed_post.title, latest_post.title])
    expect(doc.at_css('[data-testid="event-articles-sort-nav"] [aria-current="page"]').text.strip).to eq("Popular")
    expect(doc.at_css('[data-testid="event-articles-filter-nav"]')).to be_nil

    get event_feed_path(sort: "latest")
    expect(rendered_titles).to eq([latest_post.title, discussed_post.title, popular_post.title])
    expect(doc.at_css('[data-testid="event-articles-sort-nav"] [aria-current="page"]').text.strip).to eq("Latest")

    get event_feed_path(sort: "discussed")
    expect(rendered_titles).to eq([discussed_post.title, latest_post.title, popular_post.title])
    expect(doc.at_css('[data-testid="event-articles-sort-nav"] [aria-current="page"]').text.strip)
      .to eq("Most discussed")

    get event_feed_path(sort: ["latest"], filter: ["mine"], page: ["2"])
    expect(response).to have_http_status(:ok)
    expect(rendered_titles).to eq([popular_post.title, discussed_post.title, latest_post.title])
  end

  it "filters to the signed-in author's posts with private no-store headers and falls back when signed out",
     :aggregate_failures do
    get event_feed_path(filter: "mine")
    expect(rendered_titles).to eq([popular_post.title, discussed_post.title, latest_post.title])
    expect(doc.at_css('[data-testid="event-articles-filter-nav"]')).to be_nil

    sign_in author
    get event_feed_path(filter: "mine", sort: "latest")
    parsed = doc
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(response.headers["Surrogate-Control"]).to include("no-store")
    expect(rendered_titles(parsed)).to eq([latest_post.title])
    expect(parsed.at_css('[data-testid="event-articles-filter-nav"] [aria-current="page"]').text.strip)
      .to eq("My posts")
    expect(parsed.css('[data-testid="event-articles-sort-nav"] a').pluck("href")).to eq(
      [
        event_feed_path(filter: "mine", anchor: "event-articles"),
        event_feed_path(filter: "mine", sort: "latest", anchor: "event-articles"),
        event_feed_path(filter: "mine", sort: "discussed", anchor: "event-articles"),
      ],
    )

    sign_out author
    sign_in viewer_without_posts
    get event_feed_path(filter: "mine", sort: "discussed")
    empty_doc = doc
    expect(response.headers["Cache-Control"]).to include("private", "no-store")
    expect(empty_doc.at_css("#event-articles-container")).to be_nil
    expect(empty_doc.at_css('[data-testid="event-articles-empty"]').text)
      .to include(I18n.t("views.events.event_articles.empty.mine"))
    expect(empty_doc.at_css('[data-testid="event-articles-empty"] a')["href"])
      .to eq(event_feed_path(sort: "discussed", anchor: "event-articles"))
  end

  it "paginates event posts without COUNT(*) queries and provides recovery on out-of-range pages",
     :aggregate_failures do
    busy_event = create(:event, published: true, type_of: :conference, allow_articles: true,
                                title: "Busy Summit", start_time: 1.day.ago, end_time: 1.day.from_now)
    16.times do |idx|
      article = create(:article, user: author, event: busy_event, title: "Summit Post #{format('%02d', idx)}",
                                 published: true, with_tags: false, with_main_image: false)
      article.update_columns(hotness_score: 200 - idx, published_at: (idx + 1).minutes.ago)
    end

    queries = []
    callback = ->(_n, _s, _f, _id, payload) { queries << payload[:sql].to_s unless payload[:name] == "SCHEMA" }
    busy_path = ->(**opts) { event_path(busy_event.event_name_slug, busy_event.event_variation_slug, **opts) }

    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      get busy_path.call(sort: "latest")
    end

    page_one = doc
    expect(queries.grep(/COUNT\(.*FROM "articles"/i)).to be_empty
    expect(rendered_titles(page_one).size).to eq(15)
    expect(rendered_titles(page_one).first).to eq("Summit Post 00")
    expect(page_one.at_css('[data-testid="event-articles-pagination"] a[rel="prev"]')).to be_nil
    expect(page_one.at_css('[data-testid="event-articles-pagination"] a[rel="next"]')["href"])
      .to eq(busy_path.call(sort: "latest", page: 2, anchor: "event-articles"))

    get busy_path.call(sort: "latest", page: 2)
    page_two = doc
    expect(rendered_titles(page_two)).to eq(["Summit Post 15"])
    expect(page_two.at_css('[data-testid="event-articles-pagination"] a[rel="next"]')).to be_nil
    expect(page_two.at_css('[data-testid="event-articles-pagination"] a[rel="prev"]')["href"])
      .to eq(busy_path.call(sort: "latest", anchor: "event-articles"))

    get busy_path.call(sort: "latest", page: 999_999)
    empty_page = doc
    expect(response).to have_http_status(:ok)
    expect(empty_page.at_css('[data-testid="event-articles-empty"]').text)
      .to include(I18n.t("views.events.event_articles.empty.page"))
    expect(empty_page.at_css('[data-testid="event-articles-empty"] a')["href"])
      .to eq(busy_path.call(sort: "latest", anchor: "event-articles"))
  end

  it "suppresses Next at the maximum page while preserving Next on the previous page", :aggregate_failures do
    stub_const("EventsController::EVENT_ARTICLES_LIMIT", 1)
    stub_const("EventsController::EVENT_ARTICLES_MAX_PAGE", 2)

    get event_feed_path(page: 1)
    expect(rendered_titles).to eq([popular_post.title])
    expect(doc.at_css('[data-testid="event-articles-pagination"] a[rel="next"]')["href"])
      .to eq(event_feed_path(page: 2, anchor: "event-articles"))

    [2, 3].each do |requested_page|
      get event_feed_path(page: requested_page)
      max_page_doc = doc
      expect(rendered_titles(max_page_doc)).to eq([discussed_post.title])
      expect(max_page_doc.at_css('[data-testid="event-articles-pagination"] a[rel="next"]')).to be_nil
      expect(max_page_doc.at_css('[data-testid="event-articles-pagination"] a[rel="prev"]')["href"])
        .to eq(event_feed_path(anchor: "event-articles"))
    end
  end

  it "preserves active locales (fr and pt) and showcase mode=overview across feed controls", :aggregate_failures do
    create(:page, event: challenge, slug: challenge.page_slug_for(Page::SHOWCASE_SLUG_SUFFIX),
                  title: "Showcase", body_markdown: "Showcase body")
    sign_in viewer_without_posts

    get event_feed_path(locale: "fr", mode: "overview", sort: "latest")
    fr_doc = doc
    expect(fr_doc.at_css('[data-testid="event-articles-sort-nav"]').text)
      .to include(I18n.t("views.events.event_articles.sort.latest", locale: :fr))
    expect(fr_doc.css('[data-testid="event-articles-sort-nav"] a').pluck("href")).to eq(
      [
        event_feed_path(locale: "fr", mode: "overview", anchor: "event-articles"),
        event_feed_path(locale: "fr", mode: "overview", sort: "latest", anchor: "event-articles"),
        event_feed_path(locale: "fr", mode: "overview", sort: "discussed", anchor: "event-articles"),
      ],
    )
    expect(fr_doc.css('[data-testid="event-articles-filter-nav"] a').pluck("href")).to eq(
      [
        event_feed_path(locale: "fr", mode: "overview", sort: "latest", anchor: "event-articles"),
        event_feed_path(locale: "fr", mode: "overview", sort: "latest", filter: "mine", anchor: "event-articles"),
      ],
    )

    get event_feed_path(locale: "pt", mode: "overview", filter: "mine")
    pt_doc = doc
    expect(pt_doc.at_css('[data-testid="event-articles-empty"]').text)
      .to include(I18n.t("views.events.event_articles.empty.mine", locale: :pt))
    expect(pt_doc.at_css('[data-testid="event-articles-empty"] a')["href"])
      .to eq(event_feed_path(locale: "pt", mode: "overview", anchor: "event-articles"))
  end
end
