require "rails_helper"

RSpec.describe "Videos" do
  let(:unauthorized_user) { create(:user) }
  let(:authorized_user)   { create(:user, created_at: 1.month.ago) }

  before { allow(Settings::General).to receive(:enable_video_upload).and_return(true) }

  describe "GET /videos" do
    it "treats a non-scalar page param as the first page" do
      get "/videos", params: { page: [2] }

      expect(response).to have_http_status(:ok)
    end

    it "shows the video page and only includes articles with video", :aggregate_failures do
      not_video_article = create(:article, user: authorized_user)
      video_article     = create(:article, user: authorized_user)
      video_article.update_columns(
        video: "video",
        video_thumbnail_url: "https://dummyimage.com/240x180.jpg",
        title: "this video",
      )

      get "/videos"
      expect(response.body).to include "#{community_name} on Video"
      expect(response.body).to include video_article.title
      expect(response.body).not_to include not_video_article.title
    end

    def create_video(title:, tags: [], **columns)
      article = create(:article, user: authorized_user, title: title, tag_list: tags)
      article.update_columns(
        { video: "video", video_thumbnail_url: "https://dummyimage.com/240x180.jpg" }.merge(columns),
      )
      article
    end

    def rendered_video_titles
      Nokogiri::HTML(response.body).css(".media-card h2").map(&:text)
    end

    it "sorts by trending, latest, and shortest while falling back on invalid sort params", :aggregate_failures do
      create_video(title: "Trending Talk", hotness_score: 500, video_duration_in_seconds: 600, published_at: 3.days.ago)
      create_video(title: "Latest Demo", hotness_score: 100, video_duration_in_seconds: 0, published_at: 1.hour.ago)
      create_video(title: "Quick Tip", hotness_score: 200, video_duration_in_seconds: 45, published_at: 2.days.ago)

      get "/videos"
      expect(rendered_video_titles).to eq(["Trending Talk", "Quick Tip", "Latest Demo"])
      expect(response.body).to include('loading="eager"', 'fetchpriority="high"', 'data-localized="true"')
      expect(response.body).not_to include('id="index-container"')
      expect(response.headers["Cache-Control"]).to include("public")

      get "/videos", params: { sort: "latest" }
      expect(rendered_video_titles).to eq(["Latest Demo", "Quick Tip", "Trending Talk"])
      expect(response.body).to include('name="sort" value="latest"')

      get "/videos", params: { sort: "shortest" }
      expect(rendered_video_titles).to eq(["Quick Tip", "Trending Talk", "Latest Demo"])

      get "/videos", params: { sort: ["bogus"] }
      expect(response).to have_http_status(:ok)
      expect(rendered_video_titles).to eq(["Trending Talk", "Quick Tip", "Latest Demo"])
    end

    it "searches video titles safely, paginates with filters, and supports signed-in users", :aggregate_failures do
      stub_const("VideosController::VIDEOS_PER_PAGE", 2)
      3.times do |i|
        create_video(title: "Rails 100% Tip #{i + 1}", hotness_score: 100 - i, published_at: (i + 1).hours.ago)
      end
      create_video(title: "Rails 1000 Guide")

      sign_in authorized_user
      get "/videos", params: { q: "100%", sort: "latest" }
      expect(response.body).to include("2+ matching videos", "Rails 100% Tip 1")
      expect(response.body).not_to include("Rails 1000 Guide")
      expect(response.body).to include('href="/videos?page=2&amp;q=100%25&amp;sort=latest"')

      get "/videos", params: { q: "100%", sort: "latest", page: 2 }
      expect(response.body).to include("Rails 100% Tip 3", 'href="/videos?q=100%25&amp;sort=latest"')
      expect(response.body).not_to include('rel="next"')

      get "/videos", params: { q: "100%", sort: "latest", page: 9 }
      expect(response.body).to include("No videos on this page.", 'data-testid="videos-empty-first-page"')
      expect(response.body).to include('href="/videos?q=100%25&amp;sort=latest"')

      stub_const("VideosController::MAX_PAGE", 1)
      get "/videos", params: { q: "100%", sort: "latest", page: 1 }
      expect(response.body).to include("Rails 100% Tip 1", "Rails 100% Tip 2")
      expect(response.body).not_to include("Rails 100% Tip 3")
      expect(response.body).not_to include('rel="next"')

      get "/videos", params: { q: "100%", sort: "latest", page: 2 }
      expect(response.body).to include("No videos on this page.", 'data-testid="videos-empty-first-page"')
      expect(response.body).not_to include("Rails 100% Tip 1")

      oversized_query = "#{'a' * VideosController::MAX_QUERY_LENGTH}extra"
      get "/videos", params: { q: oversized_query }
      expect(response.body).to include(
        "maxlength=\"#{VideosController::MAX_QUERY_LENGTH}\"",
        "value=\"#{'a' * VideosController::MAX_QUERY_LENGTH}\"",
      )
      expect(response.body).not_to include(oversized_query)
    end

    it "renders helpful empty states with recovery links", :aggregate_failures do
      create(:tag, name: "rust")

      get "/videos"
      expect(response.body).to include("No videos have been published yet.")

      get "/videos", params: { q: "nonexistent", sort: "latest" }
      expect(response.body).to include("No videos match &quot;nonexistent&quot;.", 'href="/videos?sort=latest"')

      get "/t/rust/videos"
      expect(response.body).to include("No videos tagged #rust yet.", 'data-testid="videos-empty-all-link"')

      get "/t/rust/videos", params: { q: "async" }
      expect(response.body).to include(
        "No #rust videos match &quot;async&quot;.", 'href="/t/rust/videos"', 'href="/videos?q=async"'
      )
    end

    it "preserves fr and pt locales across links, forms, and localized copy", :aggregate_failures do
      create(:tag, name: "ruby", bg_color_hex: "#abc")
      create_video(title: "Ruby Async", tags: ["ruby"], published_at: Time.zone.local(2020, 5, 14, 12, 0, 0))

      get "/videos"
      expect(response.body).to include("May 14 &#39;20", "--tag-prefix: #aabbcc;")

      get "/locale/fr/videos", params: { sort: "latest", q: "Ruby" }
      expect(response.body).to include(
        "Plus récentes", "1 vidéo correspondante", "14 mai &#39;20", 'action="/locale/fr/videos"',
        'href="/locale/fr/videos?q=Ruby&amp;sort=shortest"', 'href="/locale/fr/t/ruby/videos?q=Ruby&amp;sort=latest"'
      )

      get "/locale/pt/t/ruby/videos", params: { sort: "shortest" }
      expect(response.body).to include(
        "Mais curtos", "Todos os vídeos", "14 de mai &#39;20",
        'action="/locale/pt/t/ruby/videos"', 'href="/locale/pt/videos?sort=shortest"'
      )
    end

    it "throttles unauthenticated video search bursts without caching 429 responses", :aggregate_failures do
      Timecop.freeze do
        memory_store = ActiveSupport::Cache::MemoryStore.new
        allow(Rails).to receive(:cache).and_return(memory_store)
        stub_const("VideosController::SEARCH_THROTTLE_LIMIT", 2)

        get "/videos", params: { q: "ruby" }
        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to include("public")

        get "/t/ruby/videos", params: { q: "ruby" }
        expect(response).to have_http_status(:ok)

        get "/t/ruby/videos", params: { q: "rails" }, headers: { "Fastly-Client-IP" => "10.0.0.2" }
        expect(response).to have_http_status(:too_many_requests)
        expect(response.headers["Cache-Control"]).to eq("no-store")
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Retry-After"].to_i).to be_between(1, VideosController::SEARCH_THROTTLE_PERIOD)

        allow(ApplicationConfig).to receive(:[]).and_call_original
        allow(ApplicationConfig).to receive(:[]).with("FASTLY_API_KEY").and_return("test-fastly-key")
        get "/videos", params: { q: "rails" }, headers: { "Fastly-Client-IP" => "10.0.0.2" }
        expect(response).to have_http_status(:ok)

        get "/videos"
        expect(response).to have_http_status(:ok)

        sign_in authorized_user
        get "/videos", params: { q: "ruby" }
        expect(response).to have_http_status(:ok)
      end
    end

    it "has a partial index covering Article.with_video", :aggregate_failures do
      index = Article.connection.indexes(:articles).detect do |idx|
        idx.name == "index_articles_on_published_at_and_id_for_videos"
      end
      expect(index).to be_present
      expect(index.columns).to eq(%w[published_at id])
      expect(index.where).to include("published = true", "video", "-4")
    end
  end

  describe "GET /t/:tag/videos" do
    it "shows only videos tagged with the specified tag" do
      # Article tagged with javascript should appear
      js_article = create(:article, user: authorized_user, tag_list: ["javascript"])
      js_article.update_columns(
        video: "video",
        video_thumbnail_url: "https://dummyimage.com/240x180.jpg",
        title: "JS video",
      )

      # Article tagged with ruby should not appear
      ruby_article = create(:article, user: authorized_user, tag_list: ["ruby"])
      ruby_article.update_columns(
        video: "video",
        video_thumbnail_url: "https://dummyimage.com/240x180.jpg",
        title: "Ruby video",
      )

      get "/t/javascript/videos"
      expect(response.body).to include js_article.title
      expect(response.body).not_to include ruby_article.title
    end
  end

  describe "GET /videos/new" do
    context "when not authorized" do
      it "redirects non-logged in users" do
        expect { get "/videos/new" }.to raise_error(Pundit::NotAuthorizedError)
      end

      it "redirects logged in users" do
        sign_in unauthorized_user
        expect { get "/videos/new" }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when authorized" do
      it "allows authorized users and exposes client-side max file size validation attributes", :aggregate_failures do
        sign_in authorized_user
        get "/videos/new"
        expect(response.body).to include "Upload Video File"
        expect(response.body).to include 'data-max-file-size-mb="6000"'
        expect(response.body).to include 'data-permitted-file-types="[&quot;video&quot;]"'
      end

      it "exposes a larger max file size for super admins" do
        super_admin = create(:user, :super_admin, created_at: 1.month.ago)
        sign_in super_admin
        get "/videos/new"
        expect(response.body).to include 'data-max-file-size-mb="20000"'
      end
    end
  end

  describe "POST /videos" do
    context "when not authorized" do
      it "redirects non-logged in users" do
        expect { post "/videos" }.to raise_error(Pundit::NotAuthorizedError)
      end

      it "redirects logged in users" do
        sign_in unauthorized_user
        expect { post "/videos" }.to raise_error(Pundit::NotAuthorizedError)
      end
    end

    context "when authorized" do
      before { sign_in authorized_user }

      it "redirects to the article's edit page for the logged in user" do
        stub_request(:get, %r{dw71fyauz7yz9\.cloudfront\.net/})
          .to_return(status: 200, body: "", headers: {})

        post "/videos", params: { article: { video: "https://www.something.com/something.mp4" } }
        expect(response).to have_http_status(:found)
      end
    end
  end
end
