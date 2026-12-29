require "rails_helper"

RSpec.describe AgentPages::RequestContext do
  def build_context(path: "/events.md", method: "GET", headers: {}, params: {})
    request = ActionDispatch::TestRequest.create("REQUEST_METHOD" => method, "PATH_INFO" => path)
    headers.each { |key, value| request.headers[key] = value }
    described_class.from_request(request, ActionController::Parameters.new(params))
  end

  before do
    Settings::General.where(var: Settings::General::GLOBAL_AGENT_PAGE_SETTINGS.keys.map(&:to_s)).delete_all
    Settings::General.clear_cache
  end

  it "resolves preview, fetcher, and live agent modes and Accept formats", :aggregate_failures do
    allow(AgentPages::Config).to receive(:fetcher_key).and_return("fetcher-secret")
    Settings::General.agent_pages_enabled = true
    Settings::General.agent_pages_enabled_user_agents = ["chatgpt-user"]
    ua = "Mozilla/5.0 (compatible; ChatGPT-User/1.0)"

    preview = build_context(params: { agent_view: "md" })
    preview.request_public_markdown!(explicit_path: true)
    expect(preview).to have_attributes(mode: :preview, format: :markdown, count_impressions?: false)

    fetcher = build_context(headers: { "X-Forem-Agent-Fetcher-Key" => "fetcher-secret" })
    fetcher.request_public_markdown!(explicit_path: true)
    expect(fetcher).to have_attributes(mode: :fetcher, format: :markdown, count_impressions?: false)

    agent = build_context(path: "/org/members", headers: { "User-Agent" => ua, "Accept" => "text/html" })
    expect(agent).to have_attributes(mode: :agent, format: :html, agent_token: "chatgpt-user", count_impressions?: true)
    agent.request_public_markdown!(explicit_path: true)
    expect(agent).to have_attributes(mode: :agent, format: :markdown)

    md_agent = build_context(path: "/org/members",
                             headers: { "User-Agent" => ua, "Accept" => "text/markdown, application/json;q=0.5" })
    expect(md_agent).to have_attributes(mode: :agent, format: :markdown)
    expect(build_context(path: "/org/members", method: "HEAD", headers: { "User-Agent" => ua }).count_impressions?)
      .to be(false)
  end

  it "activates public reader mode only for explicit Markdown paths or Markdown Accept headers", :aggregate_failures do
    browser = build_context(path: "/events", headers: { "Accept" => "text/html, text/markdown;q=0.5" })
    browser.request_public_markdown!(explicit_path: false)
    expect(browser.active?).to be(false)

    [["/events.md", "*/*", true], ["/events", "text/markdown", false]].each do |path, accept, explicit|
      ctx = build_context(path: path, headers: { "Accept" => accept })
      ctx.request_public_markdown!(explicit_path: explicit)
      expect(ctx).to have_attributes(mode: :reader, format: :markdown)
    end
  end
end
