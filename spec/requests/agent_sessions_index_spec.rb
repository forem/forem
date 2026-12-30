require "rails_helper"

RSpec.describe "AgentSessions#index" do
  let_it_be(:owner) { create(:user) }
  let_it_be(:other_user) { create(:user) }
  let_it_be(:sample_data) do
    {
      "messages" => [
        { "index" => 0, "role" => "user", "content" => [{ "type" => "text", "text" => "Hello" }] },
        { "index" => 1, "role" => "assistant", "content" => [{ "type" => "text", "text" => "Hi" }] },
      ],
      "metadata" => { "tool_name" => "claude_code", "total_messages" => 2 }
    }
  end
  let_it_be(:private_claude) do
    AgentSession.create!(
      user: owner, title: "gamma: 100% cache audit", tool_name: "claude_code", published: false,
      curated_data: sample_data, created_at: 2.days.ago, updated_at: 3.hours.ago
    )
  end
  let_it_be(:public_codex) do
    AgentSession.create!(
      user: owner, title: "Beta API refactor", tool_name: "codex", published: true,
      curated_data: sample_data, created_at: 3.days.ago, updated_at: 1.hour.ago
    )
  end
  let_it_be(:public_gemini) do
    AgentSession.create!(
      user: owner, title: "alpha prompt tuning", tool_name: "gemini_cli", published: true,
      curated_data: sample_data, created_at: 1.day.ago, updated_at: 2.hours.ago
    )
  end
  let_it_be(:other_session) do
    AgentSession.create!(
      user: other_user, title: "Someone else's session", tool_name: "claude_code", published: true,
      curated_data: sample_data
    )
  end

  def document
    Nokogiri::HTML(response.body).at_css("main.agent-session-index-page")
  end

  def session_titles
    document.css(".agent-session-list-item-title").map(&:text)
  end

  it "redirects signed-out visitors away from the sessions index" do
    get agent_sessions_path

    expect(response).to redirect_to(new_magic_link_path)
  end

  context "when signed in with multiple sessions" do
    before { sign_in owner }

    it "sets no-store caching, shows visibility badges, and scopes to the current user", :aggregate_failures do
      get agent_sessions_path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(session_titles).to eq([public_codex.title, public_gemini.title, private_claude.title])
      expect(response.body).not_to include(other_session.title)
      expect(document.css(".c-indicator").map { |el| el.text.strip }).to eq(%w[Public Public Private])
      expect(document.css('select[name="kind"] option').pluck("value"))
        .to eq(["", "claude_code", "codex", "gemini_cli"])
      expect(document.css("select[onchange]")).to be_empty
    end

    it "filters by visibility, coding agent tool, and title search while preserving compatible params",
       :aggregate_failures do
      get agent_sessions_path(filter: "public", kind: "codex", q: "refactor", sort: "title")

      doc = document
      expect(session_titles).to eq([public_codex.title])
      expect(doc.at_css('nav .crayons-tabs__item[aria-current="page"]').text.strip).to eq("Public")
      all_tab_href = doc.css("nav .crayons-tabs__item").first["href"]
      expect(all_tab_href).to include("kind=codex", "q=refactor", "sort=title")
      expect(all_tab_href).not_to include("filter=")
      expect(doc.at_css('form[role="search"] input[name="filter"]')["value"]).to eq("public")

      get agent_sessions_path(q: "100%")
      expect(session_titles).to eq([private_claude.title])

      get agent_sessions_path(filter: "private")
      expect(session_titles).to eq([private_claude.title])
    end

    it "supports created and case-insensitive title sorting and ignores malformed params", :aggregate_failures do
      get agent_sessions_path(sort: "title")
      expect(session_titles).to eq([public_gemini.title, public_codex.title, private_claude.title])

      get agent_sessions_path(sort: "created")
      expect(session_titles).to eq([public_gemini.title, private_claude.title, public_codex.title])

      get agent_sessions_path, params: { filter: ["public"], kind: "unknown", q: "   ", sort: "bogus" }
      expect(response).to have_http_status(:ok)
      expect(session_titles).to eq([public_codex.title, public_gemini.title, private_claude.title])

      get "#{agent_sessions_path}?q=alpha%00%20prompt"
      expect(response).to have_http_status(:ok)
      expect(session_titles).to eq([public_gemini.title])
      expect(document.at_css('input[name="q"]')["value"]).to eq("alpha prompt")
    end

    it "renders contextual empty states with a clear-filters recovery link", :aggregate_failures do
      get agent_sessions_path(q: "nonexistent", sort: "title")
      doc = document
      expect(doc.at_css(".agent-session-empty-state").text).to include("nonexistent")
      expect(doc.at_css(".agent-session-empty-state a")["href"]).to eq(agent_sessions_path(sort: "title"))

      get agent_sessions_path(filter: "public", kind: "claude_code")
      expect(document.at_css(".agent-session-empty-state").text)
        .to include(I18n.t("views.agent_sessions.index.empty.no_matches"))
    end

    it "preserves active locale prefixes and renders localized copy for fr and pt", :aggregate_failures do
      %w[fr pt].each do |loc|
        get agent_sessions_path(locale: loc, filter: "public")
        doc = document
        expect(response).to have_http_status(:ok)
        expect(doc.at_css("h1").text.strip).to eq(I18n.t("views.agent_sessions.index.heading", locale: loc))
        expect(doc.at_css('form[role="search"]')["action"]).to eq(agent_sessions_path(locale: loc))
        expect(doc.css("nav .crayons-tabs__item").pluck("href")).to all(start_with("/locale/#{loc}/agent_sessions"))
        expect(doc.at_css(".agent-session-list-item-title")["href"]).to start_with("/locale/#{loc}/agent_sessions/")
      end
    end
  end

  context "when signed in with only private sessions from a single tool" do
    let_it_be(:single_tool_user) { create(:user) }
    let_it_be(:only_private) do
      AgentSession.create!(
        user: single_tool_user, title: "Draft session", tool_name: "gemini_cli", published: false,
        curated_data: sample_data
      )
    end

    before { sign_in single_tool_user }

    it "hides the tool dropdown until multiple tools exist and shows visibility empty states", :aggregate_failures do
      get agent_sessions_path
      expect(document.at_css('select[name="kind"]')).to be_nil

      get agent_sessions_path(filter: "public")
      expect(document.at_css(".agent-session-empty-state").text)
        .to include(I18n.t("views.agent_sessions.index.empty.no_public"))
      expect(document.at_css(".agent-session-empty-state a")["href"]).to eq(agent_sessions_path)

      only_private.update!(published: true)
      get agent_sessions_path(filter: "private")
      expect(document.at_css(".agent-session-empty-state").text)
        .to include(I18n.t("views.agent_sessions.index.empty.no_private"))
    end
  end

  context "when signed in with no sessions" do
    let_it_be(:new_user) { create(:user) }

    before { sign_in new_user }

    it "renders the onboarding empty state without filter controls", :aggregate_failures do
      get agent_sessions_path(q: "anything", locale: "fr")
      doc = document
      expect(doc.at_css('form[role="search"]')).to be_nil
      expect(doc.at_css(".agent-session-empty-state").text)
        .to include(I18n.t("views.agent_sessions.index.empty.none", locale: :fr))
      expect(doc.at_css(".agent-session-empty-state a")["href"]).to eq(new_agent_session_path(locale: "fr"))
    end
  end
end
