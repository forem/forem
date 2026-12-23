require "rails_helper"

RSpec.describe "Collections" do
  let(:user) { create(:user) }
  let(:collection) { create(:collection, :with_articles, user: user) }

  describe "GET user collections index" do
    it "returns 200" do
      get "/#{user.username}/series"
      expect(response).to have_http_status(:ok)
    end

    it "counts published articles across collections in a single grouped query", :aggregate_failures do
      first_collection = create(:collection, :with_articles, amount: 2, user: user, slug: "first-series")
      second_collection = create(:collection, :with_articles, amount: 3, user: user, slug: "second-series")
      draft_only_collection = create(:collection, user: user, slug: "draft-series")
      create(:article, user: user, with_collection: draft_only_collection, published: false)

      count_queries = []
      collector = lambda do |_name, _start, _finish, _id, payload|
        sql = payload[:sql]
        count_queries << sql if sql.include?("COUNT(*)") && sql.include?("FROM \"articles\"")
      end

      ActiveSupport::Notifications.subscribed(collector, "sql.active_record") do
        get "/#{user.username}/series"
      end

      expect(response).to have_http_status(:ok)
      expect(count_queries.size).to eq(1)
      expect(response.body).to include("#{first_collection.slug} (2 Part Series)")
      expect(response.body).to include("#{second_collection.slug} (3 Part Series)")
      expect(response.body).to include("#{draft_only_collection.slug} (0 Part Series)")
    end

    def series_index_doc(path = "/#{user.username}/series", **params)
      get path, params: params.compact
      Nokogiri::HTML(response.body)
    end

    def create_dated_series(slug, created_days_ago, part_days_ago, published: true)
      series = create(:collection, user: user, slug: slug)
      series.update_column(:created_at, created_days_ago.days.ago)
      parts = part_days_ago.map do |days_ago|
        article = create(:article, user: user, with_collection: series, published: published)
        article.update_columns(published_at: days_ago.days.ago, crossposted_at: nil) if published
        article.reload
      end
      [series, parts]
    end

    it "sorts series by newest, latest part, or part count and shows each latest part", :aggregate_failures do
      dormant, dormant_parts = create_dated_series("dormant-series", 3, [30, 20, 10])
      active, active_parts = create_dated_series("active-series", 2, [1])
      drafts, = create_dated_series("draft-series", 1, [1], published: false)

      [[nil, "Newest", [drafts, active, dormant]],
       ["updated", "Recently updated", [active, dormant, drafts]],
       ["parts", "Most parts", [dormant, active, drafts]],
       ["invalid", "Newest", [drafts, active, dormant]]].each do |sort, label, ordered|
        doc = series_index_doc(sort: sort)
        expect(response).to have_http_status(:ok)
        expect(doc.at_css("[data-testid='series-index-sort'] a[aria-current='page']").text.strip).to eq(label)
        expect(doc.css("[data-testid='series-index-card'] h3 a").pluck("href")).to eq(ordered.map(&:path))
      end

      doc = series_index_doc
      base = "/#{user.username}/series"
      expect(doc.css("[data-testid='series-index-sort'] a").pluck("href"))
        .to eq([base, "#{base}?sort=updated", "#{base}?sort=parts"])
      cards = doc.css("[data-testid='series-index-card']").index_by { |card| card.at_css("h3 a")["href"] }
      [[active, active_parts.last], [dormant, dormant_parts.last]].each do |series, latest|
        time = cards[series.path].at_css("time")
        expect(time["datetime"]).to eq(latest.published_at.utc.iso8601)
        expect(cards[series.path].text.squish).to include("Latest part #{latest.readable_publish_date}")
      end
      expect(cards[drafts.path].at_css("time")).to be_nil
      expect(cards[drafts.path].text).to include("draft-series (0 Part Series)")
    end

    it "breaks part-count ties by newest series and sorts undated series after pre-1970 ones", :aggregate_failures do
      older, = create_dated_series("older-series", 4, [5, 4])
      newer, = create_dated_series("newer-series", 3, [7, 6])
      vintage, = create_dated_series("vintage-series", 2, [25_000])
      drafts, = create_dated_series("draft-series", 1, [1], published: false)

      { "parts" => [newer, older, vintage, drafts],
        "updated" => [older, newer, vintage, drafts] }.each do |sort, ordered|
        doc = series_index_doc(sort: sort)
        expect(doc.css("[data-testid='series-index-card'] h3 a").pluck("href")).to eq(ordered.map(&:path))
      end
    end

    it "keeps the locale prefix on sort tabs and localizes the series copy", :aggregate_failures do
      sign_in user
      create_dated_series("first-series", 2, [2])
      create_dated_series("second-series", 1, [1, 3])

      { "fr" => ["Mises à jour récemment", "Dernière partie le"],
        "pt" => ["Atualizadas recentemente", "Última parte em"] }.each do |locale, (label, latest_copy)|
        doc = series_index_doc("/locale/#{locale}/#{user.username}/series", sort: "updated")
        expect(response).to have_http_status(:ok)
        expect(doc.css("[data-testid='series-index-sort'] a").pluck("href"))
          .to all(start_with("/locale/#{locale}/#{user.username}/series"))
        expect(doc.at_css("[data-testid='series-index-sort'] a[aria-current='page']").text.strip).to eq(label)
        expect(doc.at_css("[data-testid='series-index-card']").text).to include(latest_copy)
      end
    end

    it "hides sorting for a lone series and links to the profile when there are none", :aggregate_failures do
      doc = series_index_doc
      expect(doc.at_css("[data-testid='series-index-sort']")).to be_nil
      expect(doc.at_css("main a[href='/#{user.username}']").text).to eq("Browse #{user.name}'s posts")
      expect(doc.at_css("main a[href='/#{user.username}']").parent.text.squish)
        .to eq("This user doesn't have any series. Browse #{user.name}'s posts")

      create_dated_series("solo-series", 1, [1])
      doc = series_index_doc
      expect(doc.at_css("[data-testid='series-index-sort']")).to be_nil
      expect(doc.css("[data-testid='series-index-card']").size).to eq(1)
    end
  end

  describe "GET user collection show" do
    it "returns 200" do
      get collection.path
      expect(response).to have_http_status(:ok)
    end

    it "paginates the articles in the series", :aggregate_failures do
      stub_const("CollectionsController::ARTICLES_PER_PAGE", 2)
      # Tie the publish times so ordering across pages depends on the id tiebreaker
      tied_time = 1.day.ago
      collection.articles.update_all(published_at: tied_time, crossposted_at: nil)
      articles = collection.articles.order(:id).to_a
      # Rewrite the lowest-id row so its physical position no longer matches id order
      articles.first.update_column(:title, "#{articles.first.title} (edited)")

      get collection.path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(articles.first.path, articles.second.path)
      expect(response.body).not_to include(articles.third.path)

      get collection.path, params: { page: 2 }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(articles.third.path)
      expect(response.body).not_to include(articles.first.path)
    end

    it "skips the heavy article columns when loading the series articles", :aggregate_failures do
      article_queries = []
      collector = lambda do |_name, _start, _finish, _id, payload|
        sql = payload[:sql]
        article_queries << sql if sql.include?("FROM \"articles\"") && sql.include?("\"collection_id\"")
      end

      ActiveSupport::Notifications.subscribed(collector, "sql.active_record") do
        get collection.path
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(*collection.articles.map(&:path))
      expect(article_queries).not_to be_empty
      expect(article_queries.join).not_to include("\"articles\".*", "body_markdown", "semantic_embedding",
                                                  "reading_list_document")
    end

    it "preloads context notes instead of querying them per article" do
      context_note_queries = 0
      counter = lambda do |_name, _start, _finish, _id, payload|
        context_note_queries += 1 if payload[:sql].include?("\"context_notes\"")
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get collection.path
      end

      expect(context_note_queries).to eq(1)
    end

    it "reads the listed articles' tag colors in one cache batch", :aggregate_failures do
      allow(Rails.cache).to receive(:fetch).and_call_original
      allow(Rails.cache).to receive(:fetch_multi).and_call_original

      get collection.path

      tags = collection.articles.flat_map { |article| article.decorate.cached_tag_list_array }.uniq
      expect(Rails.cache).to have_received(:fetch_multi).with(*tags.map { |tag| "view-helper-#{tag}/tag_colors" },
                                                              expires_in: 5.hours).once
      expect(Rails.cache).not_to have_received(:fetch).with(a_string_ending_with("/tag_colors"), any_args)
      expect(response.body).to include(*tags.map { |tag| %(href="/t/#{tag}") })
    end

    it "preloads reaction counts for reacted series articles in one batch", :aggregate_failures do
      reacted_articles = collection.articles.order(:id).first(2)
      reacted_articles.each do |article|
        create(:reaction, reactable: article, category: "like")
        article.update_column(:public_reactions_count, 1)
      end

      allow(Rails.cache).to receive(:read_multi).and_call_original
      allow(Rails.cache).to receive(:fetch).and_call_original

      reaction_queries = 0
      counter = lambda do |_name, _start, _finish, _id, payload|
        reaction_queries += 1 if payload[:sql].include?("FROM \"reactions\"")
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get collection.path
      end

      expect(response).to have_http_status(:ok)
      expect(reaction_queries).to eq(1)
      expect(Rails.cache).to have_received(:read_multi).with(
        *reacted_articles.map(&:reaction_counts_cache_key),
      ).once
      expect(Rails.cache).not_to have_received(:fetch).with(
        a_string_starting_with("reaction_counts_for_reactable-Article-"),
        any_args,
      )
    end

    def fetch_doc(path, **params)
      get path, params: params.compact
      Nokogiri::HTML(response.body)
    end

    def rendered_story_paths(doc)
      doc.css("#substories .crayons-story__title a").map { |link| URI.parse(link["href"]).path }
    end

    def create_series_articles(series, specs, **attrs)
      specs.map do |days_ago, reading_time, title|
        article = create(:article, user: user, with_collection: series, title: title || "Part #{days_ago}", **attrs)
        article.update_columns(published_at: days_ago.days.ago, reading_time: reading_time)
        article
      end
    end

    def article_count_queries(&block)
      queries = []
      collector = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("COUNT(*)") }
      ActiveSupport::Notifications.subscribed(collector, "sql.active_record", &block)
      queries.grep(/FROM "articles"/)
    end

    it "shows series reading summary, start CTA, and supports oldest and newest sorting", :aggregate_failures do
      series = create(:collection, user: user, slug: "rails-deep-dive")
      first, second, third = create_series_articles(series, [[3, 4, "Part 1"], [2, 6, "Part 2"], [1, 5, "Part 3"]])
      create(:article, user: user, with_collection: series, published: false).update_column(:reading_time, 99)
      [[nil, "Oldest first", [first, second, third]],
       ["newest", "Newest first", [third, second, first]],
       ["invalid", "Oldest first", [first, second, third]]].each do |sort, label, ordered|
        doc = fetch_doc(series.path, sort: sort)
        expect(response).to have_http_status(:ok)
        expect(doc.at_css("[data-testid='series-summary']").text).to include("3 parts", "15 min total read")
        start_link = doc.at_css("[data-testid='series-start-reading']")
        expect(start_link["href"]).to eq(URL.article(first))
        expect(start_link["title"]).to eq(first.title)
        expect(doc.at_css("[data-testid='series-sort-nav'] a[aria-current='page']").text.strip).to eq(label)
        expect(rendered_story_paths(doc)).to eq(ordered.map(&:path))
      end
    end

    it "handles pagination, count reuse, InstantClick params, and out-of-range pages", :aggregate_failures do
      stub_const("CollectionsController::ARTICLES_PER_PAGE", 2)
      series = create(:collection, user: user, slug: "paginated-series")
      first, second, third = create_series_articles(series, [[3, 3], [2, 7], [1, 5]])
      doc = nil
      expect(article_count_queries { doc = fetch_doc(series.path, sort: "newest", i: "i") }.size).to eq(1)
      expect(doc.at_css("[data-testid='series-summary']").text).to include("3 parts", "15 min total read")
      expect(doc.at_css("[data-testid='series-start-reading']")["href"]).to eq(URL.article(first))
      expect(rendered_story_paths(doc)).to eq([third.path, second.path])
      next_query = Rack::Utils.parse_nested_query(URI.parse(doc.at_css("nav.pagination a[rel='next']")["href"]).query)
      expect(next_query).to include("sort" => "newest", "page" => "2")
      expect(next_query).not_to have_key("i")
      doc = fetch_doc(series.path, sort: "newest", page: 2)
      expect(doc.at_css("[data-testid='series-summary']").text).to include("3 parts", "15 min total read")
      expect(doc.at_css("[data-testid='series-start-reading']")).to be_nil
      expect(rendered_story_paths(doc)).to eq([first.path])
      third.update_column(:published, false)
      expect(article_count_queries { doc = fetch_doc(series.path) }.size).to eq(1)
      expect(doc.at_css("nav.pagination")).to be_nil
      { nil => series.path, "newest" => "#{series.path}?sort=newest", "invalid" => series.path }.each do |sort, dest|
        get series.path, params: { page: 2, sort: sort }.compact
        expect(response).to redirect_to(dest)
      end
    end

    it "links Start reading to the org custom domain for signed-out readers", :aggregate_failures do
      allow(Settings::General).to receive(:app_domain).and_return("forem.com")
      org = create(:organization, custom_domain: "custom.org")
      FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(org))
      series = create(:collection, user: user, organization: org, slug: "org-series")
      first, = create_series_articles(series, [[3, 3], [2, 4], [1, 5]], organization: org)
      url = "http://forem.com#{series.path}"
      expected = "http://custom.org/#{first.slug}"
      expect(fetch_doc(url).at_css("[data-testid='series-start-reading']")["href"]).to eq(expected)
      stub_const("CollectionsController::ARTICLES_PER_PAGE", 2)
      expect(fetch_doc(url, sort: "newest").at_css("[data-testid='series-start-reading']")["href"]).to eq(expected)
    end

    it "handles single-part and empty series cleanly", :aggregate_failures do
      single_series = create(:collection, user: user, slug: "solo-series")
      only_article = create_series_articles(single_series, [[1, 4]]).first
      doc = fetch_doc(single_series.path)
      expect(doc.at_css("[data-testid='series-summary']").text).to include("1 part", "4 min total read")
      expect(doc.at_css("[data-testid='series-start-reading']")["href"]).to eq(URL.article(only_article))
      expect(doc.at_css("[data-testid='series-sort-nav']")).to be_nil

      doc = fetch_doc(create(:collection, user: user, slug: "empty-series").path, page: 2)
      expect(response).to have_http_status(:ok)
      expect(doc.css("[data-testid^='series-']")).to be_empty
      expect(doc.text).to include("This series doesn't have any articles")
    end

    it "enforces a one-minute minimum per article in total reading time", :aggregate_failures do
      series = create(:collection, user: user, slug: "short-series")
      _, second = create_series_articles(series, [[2, 0], [1, 4]])
      [CollectionsController::ARTICLES_PER_PAGE, 1].each do |per_page|
        stub_const("CollectionsController::ARTICLES_PER_PAGE", per_page)
        [[4, "5 min total read"], [0, "2 min total read"]].each do |minutes, expected|
          second.update_column(:reading_time, minutes)
          expect(fetch_doc(series.path).at_css("[data-testid='series-summary']").text).to include("2 parts", expected)
        end
      end
    end
  end

  describe "GET large user collection show" do
    it "returns the proper article count and text for a large collection", :aggregate_failures do
      amount = 6
      large_collection = create(:collection, :with_articles, amount: amount, user: user)

      get "/#{user.username}/#{large_collection.articles.first.slug}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include "#{amount - 4} more parts..."
    end
  end
end
