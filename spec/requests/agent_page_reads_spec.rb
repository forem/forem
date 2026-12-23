require "rails_helper"

RSpec.describe "Agent page read log" do
  let(:claude_code) { "Claude-User (claude-code/2.1.355; +https://support.anthropic.com/)" }
  let(:article) { create(:published_article, tag_list: "") }
  let(:sample) { 0 }

  before do
    Settings::General.public_markdown_enabled = true
    allow(AgentPageRead).to receive(:rand).and_return(sample)
  end

  def get_markdown(path, user_agent: claude_code, **params)
    get path, params: params, headers: { "User-Agent" => user_agent, "Accept" => "text/markdown" }
  end

  it "logs article reads by .md URL and Accept header without counting them anywhere else", :aggregate_failures do
    create(:billboard, placement_area: "agent_post", approved: true, published: true, tag_list: "",
                       body_markdown: "Try it. [Visit](https://ad.example.com)")

    expect do
      ["#{article.path}.md", article.path].each do |path|
        get_markdown(path)
        expect(response.media_type).to eq("text/markdown")
        expect(response.body).not_to include("ad.example.com")
      end
    end.not_to change(BillboardEvent, :count)

    expect(AgentPageRead.all).to all(
      have_attributes(article_id: article.id, path: article.path, page_type: "article", content_format: "markdown",
                      agent: "claude-user", agent_type: "user-triggered", user_agent: claude_code, counts_for: 10),
    )
    expect(AgentPageRead.count).to eq(2)
    expect(Articles::UpdatePageViewsWorker.jobs).to be_empty
    expect(Ga::TrackEventWorker.jobs).to be_empty
  end

  it "logs pages without an article, including those converted from HTML", :aggregate_failures do
    get_markdown("/index.md")
    get_markdown("/tags.md")

    expect(AgentPageRead.order(:id).pluck(:article_id, :path, :page_type))
      .to eq([[nil, "/", "feed"], [nil, "/tags", "page"]])
  end

  it "tells crawlers, other bots and unidentified clients apart" do
    ["GPTBot/1.4", "KeenableBot/1.0", "Mozilla/5.0 (Macintosh) Chrome/136.0.0.0 Safari/537.36"].each do |user_agent|
      get_markdown(article.path, user_agent: user_agent)
    end

    expect(AgentPageRead.order(:id).pluck(:agent, :agent_type))
      .to eq([%w[gptbot crawler], [nil, "other-bot"], [nil, "unidentified"]])
  end

  it "logs selected agents served through Agent Pages" do
    Settings::General.agent_pages_enabled = true
    Settings::General.agent_pages_enabled_user_agents = %w[chatgpt-user]
    get article.path, headers: { "User-Agent" => "ChatGPT-User/1.0", "Accept" => "text/html" }

    expect(AgentPageRead.sole).to have_attributes(agent: "chatgpt-user", content_format: "html")
  end

  it "does not log HEAD requests, previews, browser HTML or missing pages", :aggregate_failures do
    head article.path, headers: { "User-Agent" => claude_code, "Accept" => "text/markdown" }
    get_markdown(article.path, agent_view: "md")
    get article.path, headers: { "Accept" => "text/html" }
    expect { get_markdown("/no-such-page-here.md") }.to raise_error(ActiveRecord::RecordNotFound)

    expect(AgentPageRead.count).to eq(0)
  end

  it "still serves the page when logging fails", :aggregate_failures do
    allow(AgentPageRead).to receive(:create!).and_raise(ActiveRecord::ConnectionFailed)
    get_markdown(article.path)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(article.title)
  end

  it "drops an article's reads when the article is deleted" do
    get_markdown(article.path)
    expect { article.destroy! }.to change(AgentPageRead, :count).from(1).to(0)
  end

  context "when a read falls outside the sample" do
    let(:sample) { 1 }

    it "stores nothing" do
      get_markdown(article.path)
      expect(AgentPageRead.count).to eq(0)
    end
  end
end
