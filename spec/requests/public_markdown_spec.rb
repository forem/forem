require "rails_helper"

RSpec.describe "Public Markdown renditions" do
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

  it "keeps Markdown on organization custom-domain redirects", :aggregate_failures do
    org = create(:organization, custom_domain: "blog.example.org")
    article = create(:article, organization: org, with_main_image: false)
    FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(org))

    get "#{article.path}.md"
    expect(response).to redirect_to("http://blog.example.org/#{article.slug}.md")
    follow_redirect!
    expect(response.media_type).to eq("text/markdown")
    expect(response.headers["Link"]).to include("http://blog.example.org/#{article.slug}>")

    get "http://blog.example.org/index.md"
    expect(response.body).to include("# #{org.name}")
    expect(response.headers["Link"]).to include("http://blog.example.org/>")
  end

  it "does not advertise a rendition outside the configured path prefixes" do
    allow(AgentPages::Config).to receive(:allowed_path_prefixes).and_return(["/t/"])
    get "/", headers: { "Accept" => "text/markdown" }
    expect(response.media_type).to eq("text/html")
    expect(response.headers["Link"].to_s).not_to include("text/markdown")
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
end
