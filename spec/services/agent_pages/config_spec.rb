require "rails_helper"

RSpec.describe AgentPages::Config do
  before do
    Settings::General.where(var: Settings::General::GLOBAL_AGENT_PAGE_SETTINGS.keys.map(&:to_s)).delete_all
    Settings::General.clear_cache
  end

  describe "zero-impact defaults" do
    it "starts with live routing disabled, preview enabled, and empty Fastly dictionary" do
      expect(described_class.enabled?).to be(false)
      expect(described_class.preview_enabled?).to be(true)
      expect(described_class.enabled_user_agents).to eq([])
      expect(described_class.custom_user_agents).to eq([])
      expect(described_class.allowed_path_prefixes).to eq([])
      expect(described_class.ad_mode).to eq("billboards_only")
      expect(described_class.insert_after_paragraph).to eq(2)
      expect(described_class.fastly_dictionary_entries).to eq({})
    end
  end

  describe ".matched_enabled_agent_token" do
    it "returns nil when master switch is disabled even if agents are listed" do
      Settings::General.agent_pages_enabled = false
      Settings::General.agent_pages_enabled_user_agents = %w[chatgpt-user]

      expect(described_class.matched_enabled_agent_token("ChatGPT-User/1.0")).to be_nil
    end

    it "matches only explicitly enabled built-in agents" do
      Settings::General.agent_pages_enabled = true
      Settings::General.agent_pages_enabled_user_agents = %w[chatgpt-user]

      expect(described_class.matched_enabled_agent_token("Mozilla/5.0 ChatGPT-User/1.0")).to eq("chatgpt-user")
      expect(described_class.matched_enabled_agent_token("Mozilla/5.0 ClaudeBot/1.0")).to be_nil
    end

    it "matches custom user agents by exact case-insensitive string to match Fastly VCL" do
      Settings::General.agent_pages_enabled = true
      Settings::General.agent_pages_custom_user_agents = ["ForemCanary/1.0"]

      expect(described_class.matched_enabled_agent_token("ForemCanary/1.0")).to eq("foremcanary/1.0")
      expect(described_class.matched_enabled_agent_token("foremcanary/1.0")).to eq("foremcanary/1.0")
      expect(described_class.matched_enabled_agent_token("MyClient ForemCanary/1.0")).to be_nil
    end
  end

  describe ".path_allowed?" do
    it "excludes API, admin, asset, billboard, and metadata paths" do
      %w[/api/articles /admin/customization /assets/app.js /bb/post_sidebar /users/sign_in /robots.txt /llms.txt
         /sitemap-0.xml /favicon.ico].each do |path|
        expect(described_class.path_allowed?(path)).to be(false), "expected #{path} to be excluded"
      end
    end

    it "allows public content paths when allowed_path_prefixes is empty" do
      expect(described_class.path_allowed?("/")).to be(true)
      expect(described_class.path_allowed?("/t/javascript")).to be(true)
      expect(described_class.path_allowed?("/ben/some-post")).to be(true)
    end

    it "restricts paths when allowed_path_prefixes is configured" do
      Settings::General.agent_pages_allowed_path_prefixes = ["/t/javascript", "ben/"]

      expect(described_class.path_allowed?("/t/javascript")).to be(true)
      expect(described_class.path_allowed?("/t/javascript/top/week")).to be(true)
      expect(described_class.path_allowed?("/ben/my-post")).to be(true)
      expect(described_class.path_allowed?("/other/my-post")).to be(false)
      expect(described_class.path_allowed?("/")).to be(false)
    end
  end

  describe ".fastly_dictionary_entries" do
    it "controls the public reader independently of User-Agent routing" do
      Settings::General.public_markdown_enabled = true
      expect(described_class.fastly_dictionary_entries).to eq("__public_markdown__" => "1")
      Settings::General.public_markdown_enabled = false
      expect(described_class.fastly_dictionary_entries).to be_empty
    end

    it "produces only non-secret routing flags for enabled agents" do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("AGENT_PAGES_FETCHER_KEY").and_return("top-secret-key")

      Settings::General.agent_pages_enabled = true
      Settings::General.agent_pages_enabled_user_agents = %w[chatgpt-user google-agent]
      Settings::General.agent_pages_custom_user_agents = ["ForemCanary/1.0"]
      Settings::General.agent_pages_html_user_agents = %w[google-agent]

      entries = described_class.fastly_dictionary_entries
      expect(entries).to eq(
        "__enabled__" => "1",
        "__fetcher_enabled__" => "1",
        "chatgpt-user" => "1",
        "google-agent" => "1",
        "ua:foremcanary/1.0" => "1",
        "html:google-agent" => "1",
      )
      expect(entries.values).not_to include("top-secret-key")
    end

    it "omits __enabled__ when no agents are selected even if master switch is true" do
      Settings::General.agent_pages_enabled = true
      Settings::General.agent_pages_enabled_user_agents = []
      Settings::General.agent_pages_custom_user_agents = []

      expect(described_class.fastly_dictionary_entries).to eq({})
    end
  end

  describe "global persistence across subforem and background worker contexts" do
    it "persists settings globally with subforem_id nil" do
      RequestStore.store[:subforem_id] = 42
      Settings::General.agent_pages_enabled = true
      Settings::General.agent_pages_enabled_user_agents = %w[claude-user]

      RequestStore.store[:subforem_id] = nil
      Settings::General.clear_cache

      expect(described_class.enabled?).to be(true)
      expect(described_class.enabled_user_agents).to eq(%w[claude-user])
    ensure
      RequestStore.store[:subforem_id] = nil
    end

    it "allows clearing html_user_agents to an empty array without snapping back to defaults" do
      Settings::General.set_agent_pages_html_user_agents([])
      expect(described_class.html_user_agents).to eq([])
    end
  end
end
