require "rails_helper"

RSpec.describe AgentPages::AgentRegistry do
  describe ".all" do
    it "registers all 62 unique built-in AI agents" do
      expect(described_class.all.size).to eq(62)
      expect(described_class.tokens.uniq.size).to eq(62)
    end

    it "flags agents currently blocked in bad_bot_detection.vcl" do
      blocked = described_class.all.filter_map { |agent| agent.token if agent.blocked_by_bad_bot_vcl }
      expect(blocked).to match_array(%w[amazonbot bytespider rednote-websearch-bot])
    end

    it "marks Google AI fetchers as HTML-default" do
      expect(described_class.find("google-agent")).to be_html_default
      expect(described_class.find("google-gemini-app")).to be_html_default
      expect(described_class.find("chatgpt-user")).not_to be_html_default
      expect(described_class.find("claudebot")).not_to be_html_default
    end
  end

  describe ".match_user_agent" do
    it "matches case-insensitive substring tokens" do
      ua = "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko); compatible; ChatGPT-User/1.0; +https://openai.com/bot"
      expect(described_class.match_user_agent(ua)&.token).to eq("chatgpt-user")
    end

    it "matches the exact 'Google' user-agent only for google-gemini-app" do
      expect(described_class.match_user_agent("Google")&.token).to eq("google-gemini-app")
      expect(described_class.match_user_agent("google")&.token).to eq("google-gemini-app")
      expect(described_class.match_user_agent("Mozilla/5.0 (compatible; Googlebot/2.1)")).to be_nil
      expect(described_class.match_user_agent("Mozilla/5.0 AppleWebKit/537.36 GoogleOther")).to be_nil
    end

    it "does not match standard browsers or excluded search crawlers" do
      browser_ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/130.0 Safari/537.36"
      expect(described_class.match_user_agent(browser_ua)).to be_nil
      expect(described_class.match_user_agent("Mozilla/5.0 (compatible; bingbot/2.0)")).to be_nil
      expect(described_class.match_user_agent("Mozilla/5.0 (Macintosh; Intel Mac OS X) Applebot/0.1")).to be_nil
    end

    it "keeps ForemNative.agent_pages_match_user_agent in exact sync with all 62 registered agents" do
      described_class::ENTRIES.each do |entry|
        sample_ua = entry.exact? ? entry.exact_match_value : "Mozilla/5.0 #{entry.token.upcase}/1.0"
        expect(ForemNative.agent_pages_match_user_agent(sample_ua)).to eq(entry.token)
        expect(described_class.match_user_agent(sample_ua)).to eq(entry)
      end
    end
  end

  describe "Fastly VCL consistency" do
    let(:agent_vcl) { Rails.root.join("config/fastly/snippets/agent_page_routing.vcl").read }
    let(:safe_params_vcl) { Rails.root.join("config/fastly/snippets/safe_params_list.vcl").read }

    it "keeps agent_page_routing.vcl in exact sync with the built-in substring regex" do
      expect(agent_vcl).to include(described_class.vcl_substring_pattern)
      expect(agent_vcl).to include('if (var.ua_lower == "google")')
      expect(agent_vcl).to include('set var.agent_token = "google-gemini-app";')
      expect(agent_vcl).to include('table.lookup(forem_agent_routing, "__enabled__", "") == "1"')
      expect(agent_vcl).to include("sub vcl_hash {")
      expect(agent_vcl).to include("set req.hash += req.http.X-Forem-Agent-Variant;")
      expect(agent_vcl).to include("sub vcl_fetch {")
    end

    it "marks all variant-marked responses uncacheable in vcl_fetch" do
      expect(agent_vcl).to include("set beresp.ttl = 0s;")
      expect(agent_vcl).to include("set beresp.cacheable = false;")
      expect(agent_vcl).to include('set beresp.http.Surrogate-Control = "no-store";')
    end

    it "allows agent_view through safe_params_list.vcl" do
      expect(safe_params_vcl).to include("|agent_view|")
    end
  end
end
