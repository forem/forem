require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe "Agent Pages end-to-end delivery" do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, profile_image: nil) }
  let_it_be(:tag) { create(:tag, name: "javascript", short_summary: "JS community tag") }
  let_it_be(:article) do
    create(
      :article,
      user: user,
      with_main_image: false,
      body_markdown: <<~MD,
        ---
        title: Building Fast Edge Routers
        published: true
        tags: #{tag.name}
        ---

        First body paragraph explaining edge routing.

        Second body paragraph with details.

        Third paragraph wrapping up.
      MD
    )
  end

  let(:chatgpt_ua) do
    "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; ChatGPT-User/1.0; +https://openai.com/bot"
  end
  let(:claude_ua) { "Mozilla/5.0 (compatible; ClaudeBot/1.0)" }
  let(:browser_ua) do
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"
  end

  def create(name, *traits, **options)
    return super(:user, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:with_main_image] = false unless options.key?(:with_main_image)
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
    elsif name == :billboard
      options[:organization] = nil unless options.key?(:organization) || options.key?(:organization_id)
    end
    super
  end

  before do
    Settings::General.where(var: Settings::General::GLOBAL_AGENT_PAGE_SETTINGS.keys.map(&:to_s)).delete_all
    Settings::General.clear_cache
    BillboardPlacementAreaConfig.bust_cache
  end

  describe "zero-impact defaults when first deployed" do
    it "serves normal HTML with no agent headers to browsers and AI agents alike", :aggregate_failures do
      get article.path, headers: { "User-Agent" => browser_ua }
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.headers["X-Forem-Agent-Page"]).to be_nil

      get article.path, headers: { "User-Agent" => chatgpt_ua }
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.headers["X-Forem-Agent-Page"]).to be_nil
    end
  end

  describe "preview parameter (?agent_view=) before live rollout" do
    it "serves Markdown, browser-inline text/plain, and script-free Slim HTML previews with zero impressions",
       :aggregate_failures do
      billboard = create(
        :billboard,
        placement_area: "agent_post",
        type_of: "external",
        approved: true,
        published: true,
        tag_list: tag.name,
        body_markdown: "Sponsored: Preview Sponsor. [Learn more](https://sponsor.example.com)",
      )

      expect do
        get "#{article.path}?agent_view=1", headers: { "User-Agent" => "curl/8.4.0", "Accept" => "*/*" }
      end.not_to change(BillboardEvent, :count)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.headers).to include(
        "X-Forem-Agent-Preview" => "1",
        "X-Robots-Tag" => "noindex, nofollow",
        "X-Forem-Agent-Billboard-Id" => billboard.id.to_s,
      )
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.body).to include("title: Building Fast Edge Routers")
      expect(response.body).to include("https://sponsor.example.com?bb=#{billboard.id}")

      browser_headers = { "User-Agent" => browser_ua, "Accept" => "text/html,application/xhtml+xml" }
      get "#{article.path}?agent_view=1", headers: browser_headers
      expect(response.media_type).to eq("text/plain")
      expect(response.headers["X-Forem-Agent-Content-Type"]).to eq("text/markdown; charset=utf-8")

      get "#{article.path}?agent_view=md", headers: browser_headers
      expect(response.media_type).to eq("text/markdown")

      get "#{article.path}?agent_view=html"
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.headers["X-Forem-Agent-Format"]).to eq("html")
      expect(response.body).to include("<h1>Building Fast Edge Routers</h1>")
      expect(response.body).to include('<meta name="robots" content="noindex, nofollow">')
      expect(response.body).not_to include("<script")
    end

    it "previews tag, home feed, user profile, custom page, and fallback HTML pages", :aggregate_failures do
      article
      custom_page = create(:page, slug: "agent-about", title: "About Forem", body_markdown: "Community mission.",
                                  is_top_level_path: true)

      get "/t/#{tag.name}?agent_view=1"
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Forem-Agent-Page"]).to eq("1")
      expect(response.body).to include("content_type: tag", "Building Fast Edge Routers")

      get "/?agent_view=1"
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Forem-Agent-Page"]).to eq("1")
      expect(response.body).to include("content_type: feed")

      get "/#{user.username}?agent_view=1"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("content_type: user_profile", user.username)

      get "/#{custom_page.slug}?agent_view=1"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("content_type: page", "Community mission.")

      get "/tags?agent_view=1"
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Forem-Agent-Page"]).to eq("1")
    end
  end

  describe "gradual agent-by-agent rollout" do
    before do
      Settings::General.agent_pages_enabled = true
      Settings::General.agent_pages_enabled_user_agents = %w[chatgpt-user google-agent]
    end

    it "serves Markdown and Slim HTML with billboard impressions for enabled agents, and ad-free pages to fetchers",
       :aggregate_failures do
      billboard = create(
        :billboard,
        placement_area: "agent_post",
        approved: true,
        published: true,
        tag_list: tag.name,
        body_markdown: "Sponsored: Live Agent Ad. [Visit](https://ad.example.com)",
      )

      expect do
        get article.path, headers: { "User-Agent" => chatgpt_ua, "Accept" => "*/*" }
      end.to change(BillboardEvent, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/markdown")
      expect(response.headers["X-Forem-Agent-Mode"]).to eq("agent")
      expect(response.headers["X-Forem-Agent-Token"]).to eq("chatgpt-user")
      expect(response.headers["X-Robots-Tag"]).to be_nil
      expect(response.headers["X-Forem-Agent-Billboard-Id"]).to eq(billboard.id.to_s)
      expect(response.body).to include("https://ad.example.com?bb=#{billboard.id}")

      get article.path, headers: { "User-Agent" => chatgpt_ua, "Accept" => "text/html" }
      expect(response.media_type).to eq("text/html")
      expect(response.headers["X-Forem-Agent-Format"]).to eq("html")
      expect(response.body).to include('<aside data-forem-agent-ad="true"')
      expect(response.body).not_to include("<script")

      get article.path, headers: { "User-Agent" => "Google-Agent/1.0", "Accept" => "*/*" }
      expect(response.media_type).to eq("text/html")
      expect(response.headers["X-Forem-Agent-Format"]).to eq("html")

      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("AGENT_PAGES_FETCHER_KEY").and_return("origin-fetcher-secret")

      expect do
        get article.path, headers: {
          "User-Agent" => "PartnerFetcher/1.0",
          "X-Forem-Agent-Fetcher-Key" => "origin-fetcher-secret"
        }
      end.not_to change(BillboardEvent, :count)

      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Forem-Agent-Mode"]).to eq("fetcher")
      expect(response.headers["X-Forem-Agent-Billboard-Id"]).to be_nil
      expect(response.body).not_to include("Live Agent Ad")

      get article.path, headers: {
        "User-Agent" => "PartnerFetcher/1.0",
        "X-Forem-Agent-Fetcher-Key" => "wrong-secret"
      }
      expect(response.headers["X-Forem-Agent-Page"]).to be_nil
    end

    it "leaves non-enabled agents, browsers, disallowed paths, drafts, and private Forem pages untouched",
       :aggregate_failures do
      get article.path, headers: { "User-Agent" => claude_ua }
      expect(response.media_type).to eq("text/html")
      expect(response.headers["X-Forem-Agent-Page"]).to be_nil

      get article.path, headers: { "User-Agent" => browser_ua }
      expect(response.media_type).to eq("text/html")
      expect(response.headers["X-Forem-Agent-Page"]).to be_nil

      Settings::General.agent_pages_allowed_path_prefixes = ["/t/"]

      get "/t/#{tag.name}", headers: { "User-Agent" => chatgpt_ua }
      expect(response.headers["X-Forem-Agent-Page"]).to eq("1")
      expect(response.media_type).to eq("text/markdown")

      get article.path, headers: { "User-Agent" => chatgpt_ua }
      expect(response.headers["X-Forem-Agent-Page"]).to be_nil
      expect(response.media_type).to eq("text/html")

      Settings::General.agent_pages_allowed_path_prefixes = []
      draft = create(:article, user: user, published: false, title: "Secret Draft")
      expect { get "#{draft.path}?agent_view=1" }.to raise_error(ActiveRecord::RecordNotFound)

      allow(Settings::UserExperience).to receive(:public).and_return(false)
      get article.path, headers: { "User-Agent" => chatgpt_ua }
      expect(response.headers["X-Forem-Agent-Page"]).to be_nil
    end
  end

  describe "Admin Config settings update and Fastly dictionary sync" do
    before do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_API_KEY").and_return("fastly-key")
      allow(ApplicationConfig).to receive(:[]).with("FASTLY_SERVICE_ID").and_return("fastly-svc")
      allow(AgentPages::SyncFastlyRoutingWorker).to receive(:perform_async)
    end

    it "renders the Agent Pages section, updates settings, clears unchecked agents, and enqueues Fastly sync",
       :aggregate_failures do
      sign_in create(:user, :super_admin, :without_profile)

      get admin_config_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Agent Pages &amp; Agent Billboards", "chatgpt-user", "forem_agent_routing")

      post admin_settings_general_settings_path, params: {
        settings_general: {
          agent_pages_enabled: "1",
          agent_pages_preview_enabled: "1",
          agent_pages_enabled_user_agents: ["", "chatgpt-user", "claude-user"],
          agent_pages_custom_user_agents: "ForemCanary/1.0",
          agent_pages_allowed_path_prefixes: "/t/, /ben/",
          agent_pages_ad_mode: "billboards_first",
          agent_pages_billboard_insert_after_paragraph: "3"
        }
      }

      expect(response).to have_http_status(:ok)
      expect(AgentPages::Config.enabled?).to be(true)
      expect(AgentPages::Config.enabled_user_agents).to eq(%w[chatgpt-user claude-user])
      expect(AgentPages::Config.custom_user_agents).to eq(%w[foremcanary/1.0])
      expect(AgentPages::Config.allowed_path_prefixes).to eq(%w[/t/ /ben/])
      expect(AgentPages::Config.ad_mode).to eq("billboards_first")
      expect(AgentPages::Config.insert_after_paragraph).to eq(3)
      expect(AgentPages::SyncFastlyRoutingWorker).to have_received(:perform_async).once

      post admin_settings_general_settings_path, params: {
        settings_general: {
          agent_pages_enabled: "0",
          agent_pages_enabled_user_agents: [""]
        }
      }

      expect(response).to have_http_status(:ok)
      expect(AgentPages::Config.enabled?).to be(false)
      expect(AgentPages::Config.enabled_user_agents).to eq([])
      expect(AgentPages::SyncFastlyRoutingWorker).to have_received(:perform_async).twice
    end

    it "still enqueues Fastly sync when routing keys persisted before a sibling setting validation failed" do
      allow(Settings::Upsert).to receive(:call) do |params, _klass|
        Settings::General.agent_pages_enabled = true
        Settings::General.agent_pages_enabled_user_agents = Array(params[:agent_pages_enabled_user_agents])
        instance_double(Settings::Upsert, success?: false, errors: ["Invalid sibling setting"])
      end

      result = Settings::General::Upsert.call(
        agent_pages_enabled: true,
        agent_pages_enabled_user_agents: %w[chatgpt-user],
        agent_pages_external_decision_timeout_ms: -5,
      )

      expect(result).not_to be_success
      expect(AgentPages::SyncFastlyRoutingWorker).to have_received(:perform_async).once
    end
  end

  describe "timeframe tag pagination and template-backed pages" do
    it "preserves tag timeframe pagination links and renders signed-in previews of home, latest, and tag feeds",
       :aggregate_failures do
      ruby_tag = create(:tag, name: "ruby", supported: true)
      published_story = create(:article, user: user, published: true, tags: "ruby", score: 20)

      get "/t/#{ruby_tag.name}/top/week?agent_view=1", headers: { "User-Agent" => "curl/8.0" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("/t/ruby/top/week?page=2")

      get "/t/#{ruby_tag.name}/latest?agent_view=1", headers: { "User-Agent" => "curl/8.0" }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("/t/ruby/latest?page=2")

      sign_in user
      browser_headers = { "User-Agent" => browser_ua, "Accept" => "text/html" }

      get "/?agent_view=1", headers: browser_headers
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Forem-Agent-Page"]).to eq("1")
      expect(response.body).to include(published_story.title)

      get "/latest?agent_view=1", headers: browser_headers
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(published_story.title)

      get "/t/#{ruby_tag.name}?agent_view=1", headers: browser_headers
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(published_story.title)
    end

    it "prefers processed_html over retained body_markdown for template-backed pages" do
      template_page = instance_double(
        Page,
        uses_page_template?: true,
        body_markdown: "Stale retained markdown",
        processed_html: "<main><h2>Fresh Template Content</h2><p>Rendered from template.</p></main>",
        body_html: nil,
        title: "Template Page",
        slug: "template-page",
        description: "Template desc",
        organization: nil,
        updated_at: Time.current,
      )

      doc = AgentPages::Builders::PageBuilder.build(page: template_page, canonical_url: "https://dev.to/template-page")
      expect(doc.body_markdown).to include("Fresh Template Content")
      expect(doc.body_markdown).not_to include("Stale retained markdown")

      org = build(:organization, name: "Acme", slug: "acme", summary: "Acme org")
      org_doc = AgentPages::Builders::OrganizationBuilder.build(
        organization: org,
        org_page: template_page,
        canonical_url: "https://dev.to/acme",
      )
      expect(org_doc.body_markdown).to include("Fresh Template Content")
      expect(org_doc.body_markdown).not_to include("Stale retained markdown")
    end
  end
end
