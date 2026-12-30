require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Articles" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:second_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:organization, refind: true) { create(:organization) }

  let(:tag) { build_stubbed(:tag) }

  def create(name, *traits, **options)
    if name == :user
      traits = [:without_profile, *traits] unless traits.include?(:without_profile)
      options = { profile_image: nil }.merge(options)
    elsif name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end
    super(name, *traits, **options)
  end

  def create_test_article(**attrs)
    create(:article, user: user, **attrs)
  end

  describe "GET /feed(/:username|/:tag_name)" do
    it "returns rss+xml with featured articles, tags, caching headers, and no image tag", :aggregate_failures do
      featured_article = create_test_article(featured: true, with_tags: true)
      not_featured_article = create_test_article(featured: false,
                                                 score: Settings::UserExperience.home_feed_minimum_score - 1)

      get feed_path

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/xml")
      expect(response.body).to include("<link>#{URL.url}</link>", featured_article.title)
      expect(response.body).not_to include("<image>", not_featured_article.title)
      expect(Feedjira.parse(response.body).entries.first.categories).to match_array(featured_article.tag_list)
      expect(response.headers["Cache-Control"].split(", ")).to match_array(%w[public no-cache])
      expect(response.headers["Surrogate-Control"].split(", "))
        .to match_array(%w[max-age=600 stale-while-revalidate=30 stale-if-error=86400])
      expect(response.headers["Surrogate-Key"].split)
        .to contain_exactly("articles-feed", "articles/#{featured_article.id}")
      expect(response.headers["X-Accel-Expires"]).to eq("600")
    end

    it "returns not found when no articles match or the feed target/format is invalid", :aggregate_failures do
      expect { get feed_path }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get user_feed_path(user.username) }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get tag_feed_path(tag.name) }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get user_feed_path("unknown") }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "/feed.zip" }.to raise_error(ActiveRecord::RecordNotFound)
      expect { get "/feed/tag/unknown" }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "filters user and organization feeds with their respective URLs and composite profile image tags",
       :aggregate_failures do
      user_article = create_test_article(user: user)
      organization_article = create_test_article(user: second_user, organization: organization)

      get user_feed_path(user.username)
      expect(response.body).to include(
        user_article.title, "<image>", "<url>#{app_url(user.profile_image_90)}</url>",
        "<title>#{community_name}: #{user.name}</title>", "<link>#{URL.user(user)}</link>",
        "</image>", "<dc:creator>#{user.name}</dc:creator>"
      )
      expect(response.body).not_to include(organization_article.title)

      get user_feed_path(organization.slug)
      expect(response.body).not_to include(user_article.title)
      expect(response.body).to include(
        organization_article.title, "<link>#{URL.organization(organization)}</link>",
        "<image>", "<url>#{app_url(organization.profile_image_90)}</url>",
        "<title>#{community_name}: #{organization.name}</title>", "<link>#{URL.user(organization)}</link>", "</image>"
      )
    end

    context "with scored articles" do
      before do
        allow(Settings::UserExperience).to receive(:home_feed_minimum_score).and_return(10)
      end

      it "does not contain non featured articles with a score below Settings::UserExperience.home_feed_minimum_score" do
        create_test_article(featured: false, score: Settings::UserExperience.home_feed_minimum_score - 1)

        expect { get feed_path }.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "contains non featured articles with a score at or above Settings::UserExperience.home_feed_minimum_score",
         :aggregate_failures do
        equal_score_article = create_test_article(featured: false,
                                                  score: Settings::UserExperience.home_feed_minimum_score)
        above_score_article = create_test_article(featured: false,
                                                  score: Settings::UserExperience.home_feed_minimum_score + 1)

        get feed_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(equal_score_article.title, above_score_article.title)
      end
    end
  end

  describe "GET /feed/latest" do
    let!(:last_article) { create_test_article(featured: true) }
    let!(:not_featured_article) { create_test_article(featured: false) }
    let!(:article_with_low_score) { create_test_article(score: Articles::Feeds::Latest::MINIMUM_SCORE) }
    let!(:article_with_mid_score) do
      create_test_article(score: Settings::UserExperience.home_feed_minimum_score)
    end

    before { get "/feed/latest" }

    it "contains latest articles" do
      expect(response.body).to include(last_article.title, not_featured_article.title, article_with_mid_score.title)
      expect(response.body).not_to include(article_with_low_score.title)
    end
  end

  describe "GET /feed/tag" do
    context "when :tag param is given and tag exists" do
      it "returns only articles for that tag with category, full tag URL, and no image tag", :aggregate_failures do
        tag_article = create_test_article(tags: tag.name)
        other_article = create_test_article(tags: ["foobar"])

        get tag_feed_path(tag.name)

        rss_feed = Feedjira.parse(response.body)
        titles = rss_feed.entries.map(&:title)

        expect(titles).not_to include(other_article.title)
        expect(titles).to include(tag_article.title)
        expect(rss_feed.entries.first.categories).to include(tag.name)
        expect(response.body).to include("<link>#{tag_url(tag)}</link>")
        expect(response.body).not_to include("<image>")
      end

      it "preloads article authors instead of loading each one separately" do
        authors = [user, second_user]
        authors.each { |author| create_test_article(user: author, tags: tag.name) }

        user_lookups = []
        callback = lambda do |*, payload|
          user_lookups << payload[:sql] if payload[:sql].match?(/FROM "users" WHERE "users"."id" = /)
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get tag_feed_path(tag.name) }

        rss_feed = Feedjira.parse(response.body)
        expect(rss_feed.entries.map(&:author)).to include(*authors.map(&:name))
        expect(user_lookups).to be_empty
      end
    end

    context "when :tag param is given and tag exists and is an alias" do
      before do
        create_test_article(tags: tag.name)
        alias_tag = create(:tag, alias_for: tag.name)
        get "/feed/tag/#{alias_tag.name}"
      end

      it "returns only articles for the aliased for tag" do
        tag_article = Article.cached_tagged_with(tag.name).take

        expect(response.body).to include(tag_article.title)
      end
    end
  end

  describe "GET /new" do
    before { sign_in user }

    context "with authorized user" do
      it "returns a new article with canonical url and without querying tags when template param is absent",
         :aggregate_failures do
        tag_queries = []
        callback = lambda do |*, payload|
          tag_queries << payload[:sql] if payload[:sql].match?(/FROM "tags" WHERE "tags"."name"/)
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get "/new" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include('<link rel="canonical" href="http://forem.test/new" />')
        expect(tag_queries).to be_empty
      end
    end

    context "with authorized user with tag param" do
      it "returns a new article" do
        get "/new", params: { slug: "mytag" }
        expect(response).to have_http_status(:ok)
      end
    end

    context "with the template param" do
      let_it_be(:template_tag) { create(:tag, name: "templatetag") }

      it "prefills the editor from the matching tag without hydrating full tag columns", :aggregate_failures do
        tag_queries = []
        callback = lambda do |*, payload|
          tag_queries << payload[:sql] if payload[:sql].match?(/FROM "tags" WHERE "tags"."name"/)
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/new", params: { template: template_tag.name }
        end

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("templatetag")
        expect(tag_queries.size).to eq(1)
        expect(tag_queries.first).to include('"tags"."id", "tags"."name", "tags"."submission_template"')
        expect(tag_queries.first).not_to include('"tags".*')
      end

      it "skips querying tags when visitor is signed out", :aggregate_failures do
        sign_out user
        tag_queries = []
        callback = lambda do |*, payload|
          tag_queries << payload[:sql] if payload[:sql].match?(/FROM "tags" WHERE "tags"."name"/)
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/new/#{template_tag.name}"
        end

        expect(response).to have_http_status(:ok)
        expect(tag_queries).to be_empty
      end
    end

    it "sets canonical url with prefill" do
      get "/new?prefill=dsdweewewew"
      expect(response.body).to include('<link rel="canonical" href="http://forem.test/new" />')
    end
  end

  describe "GET /:path/edit" do
    before { sign_in user }

    it "shows v1 if article has frontmatter" do
      article = create_test_article
      get "#{article.path}/edit"
      expect(response.body).to include("crayons-article-form--v1")
    end
  end

  describe "GET /:path/manage" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    before { sign_in user }

    it "works successfully, masks page views at or below 25, and shows exact views above 25", :aggregate_failures do
      article.update_column(:page_views_count, 25)
      get "#{article.path}/manage"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Manage Your Post")
      expect(response.body).to include(CGI.escapeHTML(I18n.t("views.dashboard.article.views.lt_25")))

      article.update_column(:page_views_count, 1234)
      get "#{article.path}/manage"
      expect(response.body).to include("1,234")
      expect(response.body).not_to include(CGI.escapeHTML(I18n.t("views.dashboard.article.views.lt_25")))
    end

    it "returns unauthorized for a draft or scheduled article", :aggregate_failures do
      article.update_columns(published: false, published_at: nil)
      expect { get "#{article.path}/manage" }.to raise_error(Pundit::NotAuthorizedError)

      article.update_columns(published: true, published_at: 1.day.from_now)
      expect { get "#{article.path}/manage" }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "returns unauthorized if the user is not the author" do
      sign_in second_user
      expect { get "#{article.path}/manage" }.to raise_error(Pundit::NotAuthorizedError)
    end
  end

  describe "GET /:path/stats" do
    let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }

    before { sign_in user }

    it "renders stats and ordered reaction/gem history for the author and rejects non-authors", :aggregate_failures do
      second_user.update_column(:name, "Gem Giver")
      article.update_columns(favorited_by_user_id: second_user.id, favorited_at: 2.days.ago)

      get "#{article.path}/stats"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Stats for Your Article", "gem-history-entry", "Gem Giver")

      reactor = create(:user, name: "Newer Reactor")
      create(:reaction, reactable: article, user: reactor, category: "like", created_at: 1.day.ago)
      get "#{article.path}/stats"
      expect(response.body).to include("gem-history-entry", "Gem Giver")
      expect(response.body.index("Newer Reactor")).to be < response.body.index("gem-history-entry")

      article.update_columns(favorited_by_user_id: nil, favorited_at: nil)
      get "#{article.path}/stats"
      expect(response.body).not_to include("gem-history-entry")

      sign_in reactor
      expect { get "#{article.path}/stats" }.to raise_error(Pundit::NotAuthorizedError)
    end

    it "renders reaction breakdown counts, filters by category and gem, and blocks private categories",
       :aggregate_failures do
      second_user.update_column(:name, "Gem Giver")
      liker = create(:user, name: "Heart Fan")
      unicorn_fan = create(:user, name: "Unicorn Fan")
      article.update_columns(favorited_by_user_id: second_user.id, favorited_at: 2.days.ago)
      create(:reaction, reactable: article, user: liker, category: "like", created_at: 1.day.ago)
      create(:reaction, reactable: article, user: unicorn_fan, category: "unicorn", created_at: 12.hours.ago)
      create(:reaction, reactable: article, user: liker, category: "readinglist", created_at: 6.hours.ago)

      get "#{article.path}/stats"
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")

      doc = Nokogiri::HTML(response.body)
      filters = doc.at_css('[data-testid="reactions-history-filters"]')
      expect(filters).to be_present
      expect(filters.at_css('a[aria-current="page"]').text.squish).to eq("All 3")
      expect(filters.text.squish).to include("Like 1", "Unicorn 1", "Gem 1")
      expect(filters.text).not_to include("readinglist")

      get "#{article.path}/stats", params: { category: "unicorn" }
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css('[data-testid="reactions-history-filters"] a[aria-current="page"]').text.squish)
        .to eq("Unicorn 1")
      unicorn_entries = doc.css('[data-testid="reaction-history-entry"]')
      expect(unicorn_entries.size).to eq(1)
      expect(unicorn_entries.first&.text).to include("Unicorn Fan")
      expect(response.body).not_to include("Heart Fan", "gem-history-entry")

      get "#{article.path}/stats", params: { category: "gem" }
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css('[data-testid="reactions-history-filters"] a[aria-current="page"]').text.squish)
        .to eq("Gem 1")
      expect(doc.css('[data-testid="gem-history-entry"]').size).to eq(1)
      expect(doc.css('[data-testid="reaction-history-entry"]')).to be_empty

      %w[vomit readinglist bogus].each do |disallowed|
        get "#{article.path}/stats", params: { category: disallowed }
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css('[data-testid="reactions-history-filters"] a[aria-current="page"]').text.squish)
          .to eq("All 3")
        expect(doc.css('[data-testid="reaction-history-entry"]').size).to eq(2)
      end
    end

    it "shows localized empty states, preserves locale prefixes, and redirects signed-out visitors",
       :aggregate_failures do
      reactor = create(:user, name: "Unicorn Fan")
      create(:reaction, reactable: article, user: reactor, category: "unicorn", created_at: 1.hour.ago)

      get "/locale/fr#{article.path}/stats", params: { category: "unicorn" }
      doc = Nokogiri::HTML(response.body)
      filter_links = doc.css('[data-testid="reactions-history-filters"] a')
      expect(filter_links.map { |link| link.attr("href") }).to all(start_with("/locale/fr#{article.path}/stats"))
      expect(doc.at_css('[data-testid="reactions-history-filters"] a[aria-current="page"]').text.squish)
        .to eq("Licorne 1")

      get "/locale/pt#{article.path}/stats", params: { category: "fire" }
      doc = Nokogiri::HTML(response.body)
      empty_state = doc.at_css('[data-testid="reactions-history-empty"]')
      expect(empty_state).to be_present
      expect(empty_state.text).to include(I18n.t("views.stats.reaction_filters.empty", category: "Fogo", locale: :pt))
      expect(empty_state.at_css("a")["href"]).to eq("/locale/pt#{article.path}/stats#reactions-history")

      sign_out user
      get "#{article.path}/stats"
      expect(response).to have_http_status(:found)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to eq("no-store")
    end

    it "omits the reactions history panel when the article has no public reactions or gem", :aggregate_failures do
      get "#{article.path}/stats", params: { category: "like" }
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("reactions-history-filters", "reactions-history-empty")
    end

    context "when the article is unpublished or scheduled" do
      it "renders appropriate badges and empty states for unpublished, draft, and scheduled posts",
         :aggregate_failures do
        article.update_columns(published: false, published_at: 2.days.ago)
        get "#{article.path}/stats"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Unpublished", I18n.t("views.stats.unpublished_description"), "summary-stats")

        article.update_columns(published: false, published_at: nil)
        get "#{article.path}/stats"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Draft", 'data-testid="never-published-stats-notice"')
        expect(response.body).not_to include("summary-stats")

        article.update_columns(published: true, published_at: 2.days.from_now)
        get "#{article.path}/stats"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Scheduled", 'data-testid="never-published-stats-notice"')
        expect(response.body).not_to include("summary-stats")
      end

      it "renders a Draft badge and empty state for a canceled scheduled post before and after its scheduled date",
         :aggregate_failures do
        article.update_columns(published: true, published_at: 1.day.from_now)
        Articles::Unpublish.call(user, article)

        get "#{article.path}/stats"

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Draft")
        expect(response.body).to include(I18n.t("views.stats.never_published.draft_heading"))
        expect(response.body).to include("analytics-empty-state")
        expect(response.body).not_to include(I18n.t("views.stats.never_published.scheduled_heading"))
        expect(response.body).not_to include("Scheduled")
        expect(response.body).not_to include("summary-stats")

        Timecop.travel(2.days.from_now) do
          get "#{article.path}/stats"

          expect(response).to have_http_status(:ok)
          expect(response.body).to include("Draft")
          expect(response.body).to include(I18n.t("views.stats.never_published.draft_heading"))
          expect(response.body).to include('data-testid="never-published-stats-notice"')
          expect(response.body).not_to include("summary-stats")
          expect(response.body).not_to include("Unpublished")
        end
      end

      it "only sets data-organization-id when the viewer is an active member of the organization",
         :aggregate_failures do
        article.update!(organization: organization)

        get "#{article.path}/stats"
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css("#article")["data-organization-id"]).to be_nil

        create(:organization_membership, user: user, organization: organization, type_of_user: "member")
        get "#{article.path}/stats"
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css("#article")["data-organization-id"]).to eq(organization.id.to_s)
      end
    end
  end
end
