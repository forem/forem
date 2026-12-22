require "rails_helper"

RSpec.describe "Public Markdown renditions" do
  before { Settings::General.public_markdown_enabled = true }

  it "stops public discovery and reader rendering without disabling previews" do
    Settings::General.public_markdown_enabled = false
    get "/", headers: { "Accept" => "text/markdown" }
    expect(response.media_type).to eq("text/html")
    expect(response.headers["Link"].to_s).not_to include("text/markdown")
    get "/index.md"
    expect(response).to have_http_status(:not_found)
    get "/index.md", params: { agent_view: "html" }
    expect(response.headers["X-Forem-Agent-Mode"]).to eq("preview")
  end

  it "takes signed-in readers of shared Markdown links to the corresponding HTML page" do
    article = create(:article, with_main_image: false)
    sign_in create(:user)
    get "#{article.path}.md"
    expect(response).to redirect_to(article.path)
  end

  def expect_alternate(path)
    link = Nokogiri::HTML(response.body).at_css('head link[rel="alternate"][type="text/markdown"]')
    url = "#{request.base_url}#{path}"
    expect(link&.attr("href")).to eq(url)
    expect(response.headers["Link"]).to include(%(<#{url}>; rel="alternate"; type="text/markdown"))
  end

  it "serves the home feed at /index.md and negotiates it at the root", :aggregate_failures do
    get "/"
    expect_alternate("/index.md")
    expect(response.headers["Vary"]).to include("Accept")

    ["/index.md", "/"].each do |path|
      get path, headers: { "Accept" => (path == "/" ? "text/markdown" : "*/*") }
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.body).to include("# #{Settings::Community.community_name}")
      expect(response.headers["Link"]).to include(%(<#{request.base_url}/>; rel="canonical"))
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Vary"]).to include("Accept")
    end
  end

  it "honors HTML preference and wildcards instead of serving Markdown to browsers" do
    ["text/html, text/markdown;q=0.5", "text/markdown; charset=utf-8; q=0.1, text/*;q=0.8", "*/*",
     "text/markdown;q=0, */*", "image/png"].each do |accept|
      get "/", headers: { "Accept" => accept }
      expect(response).to have_http_status(:ok).or have_http_status(:not_acceptable)
      expect(response.media_type).not_to eq("text/markdown")
    end
  end

  it "advertises the rendition of a published article and serves its body", :aggregate_failures do
    article = create(:article, with_main_image: false)
    get article.path
    expect_alternate("#{article.path}.md")

    get "#{article.path}.md"
    expect(response.media_type).to eq("text/markdown")
    expect(response.body).to include(article.title)
    expect(response.headers["Link"]).to include(article.path)

    head article.path, headers: { "Accept" => "text/html, text/markdown" }
    expect(response.media_type).to eq("text/markdown")
    expect(response.body).to be_empty
  end

  it "does not make an unpublished article public" do
    draft = create(:article, published: false, with_main_image: false)
    expect { get "#{draft.path}.md" }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it "offers the rendered page at both Markdown entry points without a dedicated builder", :aggregate_failures do
    %w[/terms /events /tags /calendar].each do |path|
      get path
      expect_alternate("#{path}.md")
      heading = Nokogiri::HTML(response.body).at_css("h1").text.squish

      get "#{path}.md"
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.body.squish).to include(heading)
      expect(response.headers["Link"]).to include("#{path}>")

      get path, headers: { "Accept" => "text/markdown" }
      expect(response.media_type).to eq("text/markdown")
      expect(response.body.squish).to include(heading)
      expect(response.headers["Vary"]).to include("Accept")
    end
  end

  it "leaves signed-in account pages and non-HTML responses alone" do
    sign_in create(:user)
    get "/settings"
    expect(response.body).not_to include('type="text/markdown"')
    get "/robots.txt", headers: { "Accept" => "text/markdown" }
    expect(response.media_type).to eq("text/plain")
  end

  it "keeps one primary heading on the tag landing page and links to the tag rendition" do
    tag = create(:tag)
    get "/t/#{tag.name}"
    expect(Nokogiri::HTML(response.body).css("h1").size).to eq(1)
    expect_alternate("/t/#{tag.name}.md")
  end

  it "puts event summaries in the server-rendered directory and its Markdown" do
    event = create(:event, published: true, description: "Bring a project to the community demo night.")
    get "/events"
    main = Nokogiri::HTML(response.body).at_css("main")
    expect(main.at_css("h1").text.squish).to eq(I18n.t("views.events.gathering.events"))
    expect(main.text).to include(event.description)

    get "/events.md"
    expect(response.body).to include(event.description)
  end

  it "honors an FAQ editor's HTTP redirect instead of rendering a script or an empty document" do
    create(:page, slug: "faq", redirect_to_url: "/help")
    get "/faq"
    expect(response).to have_http_status(:moved_permanently)
    expect(response).to redirect_to("/help")
  end

  it "negotiates HTML before converting a public action with an explicit respond_to block" do
    org = create(:organization)
    get "/#{org.slug}/members.md"
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/markdown")
  end

  it "keeps Markdown on organization custom-domain redirects", :aggregate_failures do
    org = create(:organization, custom_domain: "blog.example.org")
    article = create(:article, organization: org, with_main_image: false)
    FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(org))

    get "/#{org.slug}/p/about.md", params: { page: 2 }
    expect(response).to redirect_to("http://blog.example.org/p/about.md?page=2")
    get "/#{org.slug}.md"
    expect(response).to redirect_to("http://blog.example.org/index.md")

    get "#{article.path}.md"
    expect(response).to redirect_to("http://blog.example.org/#{article.slug}.md")
    follow_redirect!
    expect(response.media_type).to eq("text/markdown")
    expect(response.headers["Link"]).to include("http://blog.example.org/#{article.slug}>")

    get "http://blog.example.org/index.md"
    expect(response.body).to include("# #{org.name}")
    expect(response.headers["Link"]).to include("http://blog.example.org/>")
  end

  it "sends main-site Markdown requests on an organization custom domain back to the main site", :aggregate_failures do
    create(:organization, custom_domain: "blog.example.org").then do |org|
      FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(org))
    end
    tag = create(:tag)

    ["/t/#{tag.name}/latest", "/t/#{tag.name}/top/week"].each do |path|
      get "http://blog.example.org#{path}.md"
      expect(response).to redirect_to("http://#{Settings::General.app_domain}#{path}.md")

      get "http://blog.example.org#{path}", headers: { "Accept" => "text/markdown" }
      expect(response).to redirect_to("http://#{Settings::General.app_domain}#{path}")
    end
  end

  it "converts HTML-only pages for live agents, previews and fetchers at Markdown URLs", :aggregate_failures do
    Settings::General.public_markdown_enabled = false
    Settings::General.agent_pages_enabled = true
    Settings::General.agent_pages_enabled_user_agents = ["chatgpt-user"]
    allow(AgentPages::Config).to receive(:fetcher_key).and_return("fetcher-secret")
    org = create(:organization)
    clients = {
      "agent" => [{}, { "User-Agent" => "Mozilla/5.0 (compatible; ChatGPT-User/1.0)" }],
      "preview" => [{ agent_view: "md" }, {}],
      "fetcher" => [{}, { "X-Forem-Agent-Fetcher-Key" => "fetcher-secret" }]
    }

    clients.each do |mode, (params, headers)|
      ["/events.md", "/#{org.slug}/members.md"].each do |path|
        get path, params: params, headers: headers
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("text/markdown")
        expect(response.headers["X-Forem-Agent-Mode"]).to eq(mode)
        expect(response.headers["Link"]).to include("#{path.delete_suffix('.md')}>")
      end
    end

    get "/#{org.slug}/members", headers: {
      "User-Agent" => "Mozilla/5.0 (compatible; ChatGPT-User/1.0)",
      "Accept" => "text/markdown, application/json;q=0.5"
    }
    expect(response.media_type).to eq("text/markdown")
  end

  it "keeps the sign-in form out of Markdown discovery", :aggregate_failures do
    get "/magic_links/new"
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include('type="text/markdown"')
    expect(response.headers["Link"].to_s).not_to include("text/markdown")

    get "/magic_links/new.md"
    expect(response).to have_http_status(:not_found)
  end

  it "does not advertise a rendition outside the configured path prefixes" do
    allow(AgentPages::Config).to receive(:allowed_path_prefixes).and_return(["/t/"])
    get "/", headers: { "Accept" => "text/markdown" }
    expect(response.media_type).to eq("text/html")
    expect(response.headers["Link"].to_s).not_to include("text/markdown")

    get "/index.md"
    expect(response).to have_http_status(:not_found)
  end

  it "preserves explicit and higher-quality JSON on articles" do
    article = create(:article, with_main_image: false)
    get article.path, headers: { "Accept" => "application/json, text/markdown;q=0.1" }
    expect(response.media_type).to eq("application/json")
    get article.path, headers: { "Accept" => "text/x-json, text/markdown;q=0.1" }
    expect(response.media_type).to eq("application/json")
    get article.path, params: { format: "json" }, headers: { "Accept" => "text/markdown" }
    expect(response.media_type).to eq("application/json")
  end

  it "varies negotiated JSON on Accept so the edge cannot serve it to browsers", :aggregate_failures do
    article = create(:article, with_main_image: false)
    org = create(:organization)
    json = { "Accept" => "application/json" }

    [true, false].each do |enabled|
      Settings::General.public_markdown_enabled = enabled
      [article.path, "/", "#{article.path}/comments", "/#{org.slug}/members"].each do |path|
        get path, headers: json
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq("application/json")
        expect(response.headers["Vary"].to_s.split(/,\s*/)).to include("Accept")
      end
    end

    get article.path, params: { format: "json" }
    expect(response.headers["Vary"].to_s.split(/,\s*/)).not_to include("Accept")
  end

  it "does not serve HTML fragments rendered without a layout at Markdown URLs", :aggregate_failures do
    user = create(:user)
    get "/profile_preview_cards/#{user.id}.md"
    expect(response).to have_http_status(:not_found)
    expect(response.body).to be_empty
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["Surrogate-Control"]).to eq("no-store")

    get "/profile_preview_cards/#{user.id}"
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/html")
  end

  it "answers unacceptable and malformed Accept headers without a cacheable response", :aggregate_failures do
    org = create(:organization)

    get "/#{org.slug}/members", headers: { "Accept" => "text/plain" }
    expect(response).to have_http_status(:not_acceptable)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["Surrogate-Control"]).to eq("no-store")
    expect(response.headers["Vary"].to_s.split(/,\s*/)).to include("Accept")

    get "/", headers: { "Accept" => "text/markdown;;q=1" }
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/markdown")
  end

  it "names Accept once in Vary when Rails has already added it", :aggregate_failures do
    article = create(:article, with_main_image: false)
    plain = { "Accept" => "text/html" }
    accept_count = -> { response.headers["Vary"].to_s.split(/,\s*/).count("Accept") }

    ["/", "/terms", article.path].each do |path|
      get path, headers: plain
      expect(response.media_type).to eq("text/html")
      expect(accept_count.call).to eq(1)

      get path, headers: { "Accept" => "text/markdown" }
      expect(response.media_type).to eq("text/markdown")
      expect(accept_count.call).to eq(1)
    end
  end

  it "keeps named index content separate from the homepage" do
    page = create(:page, slug: "index", is_top_level_path: true)
    get "/index"
    expect_alternate("/index.content.md")
    get "/index.content.md"
    expect(response.body).to include("# #{page.title}")
    expect(response.headers["Link"]).to include("/index>")
  end

  it "preserves feed selectors in alternate links" do
    get "/", params: { feed_type: "curated" }
    expect_alternate("/index.md?feed_type=curated")
  end

  it "publishes only explicitly configured content signals in the wildcard robots group" do
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("ROBOTS_CONTENT_SIGNAL_SEARCH").and_return("yes")
    allow(ApplicationConfig).to receive(:[]).with("ROBOTS_CONTENT_SIGNAL_AI_INPUT").and_return("yes")
    allow(ApplicationConfig).to receive(:[]).with("ROBOTS_CONTENT_SIGNAL_AI_TRAIN").and_return(nil)
    get "/robots.txt"
    wildcard_group = response.body.split("\n\n").first
    expect(wildcard_group.lines.first.chomp).to eq("User-agent: *")
    expect(wildcard_group.lines.map(&:chomp)).to include("Content-Signal: search=yes, ai-input=yes")
    expect(response.body).not_to include("ai-train")
  end

  it "defaults only DEV's own hostname to search and live AI input, without a training declaration" do
    allow(Settings::General).to receive(:app_domain).and_return("dev.to")
    get "http://dev.to/robots.txt"
    expect(response.body.lines.grep(/^Content-Signal:/)).to eq(["Content-Signal: search=yes, ai-input=yes\n"])

    allow(Settings::General).to receive(:app_domain).and_return("community.example")
    get "http://community.example/robots.txt"
    expect(response.body).not_to include("Content-Signal:")
  end

  it "never declares content signals for a private Forem or an organization custom domain", :aggregate_failures do
    allow(ApplicationConfig).to receive(:[]).and_call_original
    allow(ApplicationConfig).to receive(:[]).with("ROBOTS_CONTENT_SIGNAL_SEARCH").and_return("yes")
    allow(ApplicationConfig).to receive(:[]).with("ROBOTS_CONTENT_SIGNAL_AI_INPUT").and_return("yes")
    org = create(:organization, custom_domain: "blog.example.org")
    FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(org))

    get "http://blog.example.org/robots.txt"
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Content-Signal:")

    allow(Settings::UserExperience).to receive(:public).and_return(false)
    get "/robots.txt"
    expect(response.body).not_to include("Content-Signal:")
  end
end
