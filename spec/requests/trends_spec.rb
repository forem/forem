require "rails_helper"

RSpec.describe "Trends" do
  describe "GET /trending" do
    it "renders the trends list" do
      allow(Images::Optimizer).to receive(:call).and_call_original
      allow(Images::Optimizer).to receive(:call)
        .with("https://example.com/ruby34.png", hash_including(width: 750))
        .and_return("https://optimized.example.com/ruby34_750.png")

      trend1 = create(:trend, name: "Ruby 3.4 release", score: 10, cover_image: "https://example.com/ruby34.png")
      create(:trend, name: "AI Agent Revolution", score: 5)

      get trending_index_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Emergent Trends", "Ruby 3.4 release", "AI Agent Revolution")
      expect(response.body).to include("https://optimized.example.com/ruby34_750.png")
      expect(response.body).to include("What the community is talking about right now.")

      # Assert surrogate keys
      expect(response.headers["Surrogate-Key"]).to include("trends")
      expect(response.headers["Surrogate-Key"]).to include(trend1.record_key)
    end
  end

  describe "GET /trending with tag filtering" do
    let(:tag_ruby) { create(:tag, name: "ruby") }
    let(:tag_python) { create(:tag, name: "python") }

    before do
      create(:trend, name: "Ruby 3.4 release", tag: tag_ruby, last_observed_at: 1.day.ago)
      create(:trend, name: "Python 3.13 release", tag: tag_python, last_observed_at: 1.day.ago)
      create(:trend, name: "AI Agent Revolution", tag: nil, last_observed_at: 1.day.ago)
    end

    it "renders all trends when no tag filter is specified" do
      get trending_index_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ruby 3.4 release", "Python 3.13 release", "AI Agent Revolution")
      expect(response.body).to include("#ruby", "#python")

      # Assert active trend tag surrogate keys
      expect(response.headers["Surrogate-Key"]).to include(tag_ruby.record_key)
      expect(response.headers["Surrogate-Key"]).to include(tag_python.record_key)
    end

    it "filters trends by tag when tag param is provided" do
      get trending_index_path, params: { tag: "ruby" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ruby 3.4 release")
      expect(response.body).not_to include("Python 3.13 release")
      expect(response.body).not_to include("AI Agent Revolution")
    end

    it "shows an empty state with recovery link when a tag has no active trends", :aggregate_failures do
      get trending_index_path, params: { tag: "nonexistent", sort: "posts" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No active trends for #nonexistent in the last 7 days.")
      expect(response.body).not_to include("AI Agent Revolution")
      expect(response.body).to include('href="/trending?sort=posts"')

      get trending_index_path, params: { tag: "visit scam.example for prizes" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ruby 3.4 release", "Python 3.13 release")
      expect(response.body).not_to include("scam.example")
    end
  end

  describe "GET /trending sorting and followed tags" do
    let_it_be(:user) { create(:user) }
    let_it_be(:tag_ruby) { create(:tag, name: "ruby") }
    let_it_be(:tag_python) { create(:tag, name: "python") }
    let_it_be(:tag_go) { create(:tag, name: "go") }
    let_it_be(:tag_rust) { create(:tag, name: "rust") }
    let_it_be(:ruby_trend) do
      create(:trend, name: "Ruby Signals", tag: tag_ruby, score: 50, articles_count: 4,
                     last_observed_at: 3.days.ago, cover_image: "https://example.com/ruby.png")
    end
    let_it_be(:python_trend) do
      create(:trend, name: "Python Packaging", tag: tag_python, score: 20, articles_count: 18,
                     last_observed_at: 2.days.ago, cover_image: "https://example.com/python.png")
    end
    let_it_be(:go_trend) do
      create(:trend, name: "Go Concurrency", tag: tag_go, score: 10, articles_count: 7,
                     last_observed_at: 1.hour.ago, cover_image: "https://example.com/go.png")
    end

    def sign_in_with_fastly_cookie(member)
      login_as(member, scope: :user, run_callbacks: false)
      cookies["remember_user_token"] = "token"
    end

    it "sorts trends by top, posts, and latest while falling back on invalid sort values", :aggregate_failures do
      get trending_index_path, params: { sort: "posts" }
      expect(response).to have_http_status(:ok)
      expect(response.body.index("Python Packaging")).to be < response.body.index("Go Concurrency")
      expect(response.body.index("Go Concurrency")).to be < response.body.index("Ruby Signals")
      expect(response.body).to include('aria-current="page" href="/trending?sort=posts"')
      expect(response.body).to include('href="/trending?sort=posts&amp;tag=ruby"')
      expect(response.body).to include('alt="Cover image for Python Packaging" loading="eager"')
      expect(response.body).to include('alt="Cover image for Ruby Signals" loading="lazy"')
      expect(response.body).not_to include("loading=&quot;lazy&quot;")

      get trending_index_path, params: { sort: "latest" }
      expect(response.body.index("Go Concurrency")).to be < response.body.index("Python Packaging")
      expect(response.body.index("Python Packaging")).to be < response.body.index("Ruby Signals")

      get trending_index_path, params: { sort: ["posts"] }
      expect(response).to have_http_status(:ok)
      expect(response.body.index("Ruby Signals")).to be < response.body.index("Python Packaging")
    end

    it "falls back to the public edge-cached view when signed out with filter=following", :aggregate_failures do
      get trending_index_path, params: { filter: "following" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ruby Signals", "Python Packaging", "Go Concurrency")
      expect(response.body).not_to include('data-testid="trends-scope-nav"')
      expect(response.headers["Cache-Control"]).to eq("public, no-cache")
      expect(response.headers["Surrogate-Control"]).to include("max-age=")
      expect(response.headers["Surrogate-Key"]).to include("trends", ruby_trend.record_key)
    end

    it "filters to followed tags (excluding hidden tags) with private no-store caching", :aggregate_failures do
      user.follow(tag_ruby)
      user.follow(tag_python).update!(explicit_points: -1.0)
      sign_in_with_fastly_cookie(user)

      get trending_index_path, params: { tag: "ruby", sort: "posts" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-testid="trends-scope-nav"', "Ruby Signals")
      expect(response.body).to include('href="/trending?filter=following&amp;sort=posts"')
      expect(response.headers["Cache-Control"]).to eq("public, no-cache")
      expect(response.headers["Surrogate-Control"]).to include("max-age=")
      expect(response.headers["Surrogate-Key"]).to include("trends")
      expect(response.headers["Set-Cookie"]).to be_blank

      get trending_index_path, params: { filter: "following", sort: "latest" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ruby Signals", "#ruby", "All my tags")
      expect(response.body).not_to include("Python Packaging", "Go Concurrency", "#python", "#go")
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Key"]).to be_nil
      expect(response.headers["Surrogate-Control"]).to be_nil

      get trending_index_path, params: { filter: "following", tag: "ruby", sort: "posts" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ruby Signals", 'href="/trending?sort=posts&amp;tag=ruby"')

      get trending_index_path, params: { filter: "following", tag: "python", sort: "posts" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No active trends for #python in your followed tags over the last 7 days.")
      expect(response.body).to include(
        'href="/trending?filter=following&amp;sort=posts"', 'href="/trending?sort=posts"'
      )
    end

    it "renders contextual empty states for My tags with recovery links", :aggregate_failures do
      sign_in_with_fastly_cookie(user)

      get trending_index_path, params: { filter: "following" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Follow tags to see emerging trends tailored to your interests.")
      expect(response.body).to include('href="/tags"', 'href="/trending"')
      expect(response.headers["Cache-Control"]).to eq("private, no-store")

      user.follow(tag_rust)
      get trending_index_path, params: { filter: "following", sort: "posts" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("None of your followed tags have active trends in the last 7 days.")
      expect(response.body).to include('href="/trending?sort=posts"', 'href="/tags"')
    end

    it "preserves active locale prefixes across scope, sort, tag, card, and recovery links", :aggregate_failures do
      user.follow(tag_ruby)
      sign_in_with_fastly_cookie(user)

      get trending_index_path(locale: :fr), params: { filter: "following", sort: "posts" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Mes tags", "Plus de publications", "Tous mes tags")
      expect(response.body).to include('href="/locale/fr/trending?sort=posts"')
      expect(response.body).to include('href="/locale/fr/trending?filter=following&amp;sort=posts&amp;tag=ruby"')
      expect(response.body).to include(%(href="/locale/fr/trending/#{ruby_trend.slug}"))
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
      expect(response.headers["Surrogate-Control"]).to be_nil
      expect(response.headers["Surrogate-Key"]).to be_nil

      get trending_index_path(locale: :pt), params: { tag: "nonexistent", sort: "latest" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Nenhuma tendência ativa para #nonexistent nos últimos 7 dias.")
      expect(response.body).to include("Explorar todas as tendências", 'href="/locale/pt/trending?sort=latest"')
    end
  end

  describe "GET /trending/:slug" do
    it "renders the trend details and list of articles" do
      allow(Images::Optimizer).to receive(:call).and_call_original
      allow(Images::Optimizer).to receive(:call)
        .with("https://example.com/ruby34_large.png", hash_including(width: 500))
        .and_return("https://optimized.example.com/ruby34_500.png")
      allow(Images::Optimizer).to receive(:call)
        .with("https://example.com/ruby34_large.png", hash_including(width: 1200))
        .and_return("https://optimized.example.com/ruby34_1200.png")

      trend = create(:trend, name: "Ruby 3.4 release", description: "Awesome discussions about Ruby 3.4 features",
                             cover_image: "https://example.com/ruby34_large.png")
      article1 = create(:article, published: true, title: "Ruby 3.4 features deep dive")
      article2 = create(:article, published: true, title: "Why I love Ruby 3.4")

      create(:trend_membership, trend: trend, article: article1, distance: 0.05)
      create(:trend_membership, trend: trend, article: article2, distance: 0.12)

      get trending_path(trend.slug)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ruby 3.4 release", "Awesome discussions about Ruby 3.4 features")
      expect(response.body).to include("Ruby 3.4 features deep dive", "Why I love Ruby 3.4")
      expect(response.body).to include("About this trend")
      expect(response.body).to include("This trend groups posts from the last 7 days that discuss similar concepts, technologies, or ideas.")

      # Assert cover image and OG/Twitter tags
      expect(response.body).to include("https://optimized.example.com/ruby34_500.png")
      expect(response.body).to include('property="og:image" content="https://optimized.example.com/ruby34_1200.png"')
      expect(response.body).to include('name="twitter:image:src" content="https://optimized.example.com/ruby34_1200.png"')

      # Assert surrogate keys
      expect(response.headers["Surrogate-Key"]).to include(trend.record_key)
      expect(response.headers["Surrogate-Key"]).to include(article1.record_key)
      expect(response.headers["Surrogate-Key"]).to include(article2.record_key)
    end

    it "projects feed columns without hydrating TOASTed article bodies or embeddings", :aggregate_failures do
      trend = create(:trend, name: "Ruby 3.4 projection")
      full_article = create(:article, published: true, title: "Deep dive on Ruby 3.4")
      status_article = create(
        :published_article,
        type_of: "status",
        title: "Status update",
        body_markdown: "",
        main_image: nil,
      )
      status_article.update_column(:processed_html, "<p>Quick Ruby 3.4 status update</p>")
      create(:trend_membership, trend: trend, article: full_article, distance: 0.05)
      create(:trend_membership, trend: trend, article: status_article, distance: 0.10)

      article_queries = []
      callback = lambda do |*, payload|
        next if payload[:name] == "SCHEMA"

        sql = payload[:sql]
        article_queries << sql if sql.include?('FROM "articles"') && sql.exclude?("COUNT(")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get trending_path(trend.slug)
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Deep dive on Ruby 3.4", "Quick Ruby 3.4 status update")
      expect(article_queries).not_to be_empty
      expect(article_queries).to all(
        exclude('"articles".*', "body_markdown", "body_html", "semantic_embedding", "reading_list_document"),
      )
    end
  end

  describe "Redirects from legacy /trends paths" do
    it "redirects from /trends to /trending" do
      get "/trends"
      expect(response).to redirect_to("/trending")
    end

    it "redirects from /trends/:slug to /trending/:slug" do
      get "/trends/some-slug"
      expect(response).to redirect_to("/trending/some-slug")
    end

    it "redirects while preserving the locale prefix if present" do
      get "/locale/fr/trends"
      expect(response).to redirect_to("/locale/fr/trending")

      get "/locale/pt/trends/some-slug"
      expect(response).to redirect_to("/locale/pt/trending/some-slug")
    end
  end
end
