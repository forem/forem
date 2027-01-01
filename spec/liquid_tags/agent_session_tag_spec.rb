require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AgentSessionTag, type: :liquid_tag do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:curated_data) do
    {
      "messages" => [
        { "index" => 0, "role" => "user", "content" => [{ "type" => "text", "text" => "Fix the bug" }] },
        { "index" => 1, "role" => "assistant", "content" => [{ "type" => "text", "text" => "Done!" }] },
      ],
      "metadata" => { "tool_name" => "claude_code" }
    }
  end
  let_it_be(:agent_session, refind: true) do
    AgentSession.create!(
      user: user,
      title: "Test Session",
      tool_name: "claude_code",
      curated_data: curated_data,
      published: true,
    )
  end

  def generate_tag(id, embedding_user: user)
    Liquid::Template.parse(
      "{% agent_session #{id} %}",
      { user: embedding_user },
    )
  end

  it "renders a valid agent session" do
    html = generate_tag(agent_session.id).render
    expect(html).to include("ltag-agent-session")
    expect(html).to include("Test Session")
    expect(html).to include("Claude Code")
    expect(html).to include("Fix the bug")
    expect(html).to include("Done!")
  end

  it "raises for non-existent session" do
    expect { generate_tag(999_999) }.to raise_error(StandardError, /not found/)
  end

  it "renders only the messages in curated_data" do
    agent_session.update!(curated_data: {
                            "messages" => [
                              {
                                "index" => 0,
                                "role" => "user",
                                "content" => [{ "type" => "text", "text" => "Fix the bug" }]
                              },
                            ],
                            "metadata" => { "tool_name" => "claude_code" }
                          })
    html = generate_tag(agent_session.id).render
    expect(html).to include("Fix the bug")
    expect(html).not_to include("Done!")
  end

  it "renders with range syntax" do
    html = Liquid::Template.parse("{% agent_session #{agent_session.id} 0..0 %}").render
    expect(html).to include("Fix the bug")
    expect(html).not_to include("Done!")
  end

  it "renders with named slice" do
    agent_session.update!(slices: [{ "name" => "intro", "indices" => [1] }])
    html = Liquid::Template.parse("{% agent_session #{agent_session.id} intro %}").render
    expect(html).to include("Done!")
    expect(html).not_to include("Fix the bug")
    expect(html).to include("intro")
  end

  it "raises for invalid syntax" do
    expect { Liquid::Template.parse("{% agent_session %}") }.to raise_error(StandardError, /Invalid/)
  end

  context "when session is unpublished" do
    let_it_be(:unpublished_session) do
      AgentSession.create!(
        user: user,
        title: "Draft Session",
        tool_name: "claude_code",
        curated_data: curated_data,
        published: false,
      )
    end

    it "allows the owner to embed their own unpublished session" do
      html = generate_tag(unpublished_session.id, embedding_user: user).render
      expect(html).to include("ltag-agent-session")
      expect(html).to include("Draft Session")
    end

    it "raises when a non-owner tries to embed an unpublished session" do
      expect do
        generate_tag(unpublished_session.id, embedding_user: other_user)
      end.to raise_error(StandardError, /owner/)
    end

    it "raises when no user context is provided for an unpublished session" do
      expect do
        Liquid::Template.parse("{% agent_session #{unpublished_session.id} %}")
      end.to raise_error(StandardError, /owner/)
    end
  end

  it "allows any user to embed a published session" do
    html = generate_tag(agent_session.id, embedding_user: other_user).render
    expect(html).to include("ltag-agent-session")
    expect(html).to include("Test Session")
  end

  it "renders when referenced by slug" do
    html = generate_tag(agent_session.slug).render
    expect(html).to include("ltag-agent-session")
    expect(html).to include("Test Session")
  end

  it "renders with slug and slice syntax" do
    agent_session.update!(slices: [{ "name" => "setup", "indices" => [0] }])
    html = Liquid::Template.parse("{% agent_session #{agent_session.slug} setup %}").render
    expect(html).to include("Fix the bug")
    expect(html).not_to include("Done!")
  end

  it "renders model-change indicator when model changes between messages" do
    session_with_models = AgentSession.create!(
      user: user,
      title: "Model Change Session",
      tool_name: "claude_code",
      published: true,
      curated_data: {
        "messages" => [
          { "index" => 0, "role" => "user", "model" => "claude-sonnet-4-5-20250514",
            "content" => [{ "type" => "text", "text" => "Hello" }] },
          { "index" => 1, "role" => "assistant", "model" => "claude-sonnet-4-5-20250514",
            "content" => [{ "type" => "text", "text" => "Hi there!" }] },
          { "index" => 2, "role" => "user", "model" => "claude-opus-4-6",
            "content" => [{ "type" => "text", "text" => "Switch" }] },
          { "index" => 3, "role" => "assistant", "model" => "claude-opus-4-6",
            "content" => [{ "type" => "text", "text" => "Switched!" }] },
        ],
        "metadata" => { "tool_name" => "claude_code", "model" => "claude-sonnet-4-5-20250514" }
      },
    )

    html = generate_tag(session_with_models.id).render
    expect(html).to include("agent-session-model-change")
    expect(html).to include("claude-opus-4-6")
  end

  it "does not render model-change indicator when model stays the same" do
    session_same_model = AgentSession.create!(
      user: user,
      title: "Same Model Session",
      tool_name: "claude_code",
      published: true,
      curated_data: {
        "messages" => [
          { "index" => 0, "role" => "user", "model" => "claude-sonnet-4-5-20250514",
            "content" => [{ "type" => "text", "text" => "Hello" }] },
          { "index" => 1, "role" => "assistant", "model" => "claude-sonnet-4-5-20250514",
            "content" => [{ "type" => "text", "text" => "Hi!" }] },
        ],
        "metadata" => { "tool_name" => "claude_code", "model" => "claude-sonnet-4-5-20250514" }
      },
    )

    html = generate_tag(session_same_model.id).render
    expect(html).not_to include("agent-session-model-change")
  end

  it "renders model badge in header when metadata has model" do
    session_with_meta_model = AgentSession.create!(
      user: user,
      title: "Model Badge Session",
      tool_name: "claude_code",
      published: true,
      curated_data: {
        "messages" => [
          { "index" => 0, "role" => "user", "content" => [{ "type" => "text", "text" => "Hi" }] },
        ],
        "metadata" => { "tool_name" => "claude_code", "model" => "claude-opus-4-6" }
      },
    )

    html = generate_tag(session_with_meta_model.id).render
    expect(html).to include("agent-session-model-badge")
    expect(html).to include("claude-opus-4-6")
  end

  it "renders tool calls with toggle" do
    session_with_tools = AgentSession.create!(
      user: user,
      title: "Tool Session",
      tool_name: "claude_code",
      published: true,
      curated_data: {
        "messages" => [
          {
            "index" => 0, "role" => "assistant",
            "content" => [
              { "type" => "tool_call", "name" => "Read", "input" => "/src/app.js", "output" => "code" },
            ]
          },
        ],
        "metadata" => {}
      },
    )

    html = generate_tag(session_with_tools.id).render
    expect(html).to include("agent-session-tool-toggle")
    expect(html).to include("Read")
    expect(html).to include("/src/app.js")
  end

  context "when a message contains a table of contents" do
    let_it_be(:toc_text) do
      <<~MARKDOWN
        - [Introduction](#introduction)
        - [What's New in v2.0?](#whats-new-in-v20)

        ## Introduction

        Intro.

        ## What's New in v2.0?

        Changes.
      MARKDOWN
    end
    let_it_be(:toc_session) do
      AgentSession.create!(
        user: user,
        title: "TOC Session",
        tool_name: "claude_code",
        published: true,
        curated_data: {
          "messages" => [
            { "index" => 0, "role" => "assistant", "content" => [{ "type" => "text", "text" => toc_text }] },
            { "index" => 1, "role" => "assistant", "content" => [{ "type" => "text", "text" => toc_text }] },
          ],
          "metadata" => {}
        },
      )
    end

    it "links every table of contents entry to a heading in the same message" do
      html = generate_tag(toc_session.id).render
      prefix = "agent-session-#{toc_session.id}"

      [0, 1].each do |index|
        expect(html).to include(%(<h2 id="#{prefix}-#{index}-introduction">))
        expect(html).to include(%(<h2 id="#{prefix}-#{index}-whats-new-in-v20">))
        expect(html).to include(%(href="##{prefix}-#{index}-introduction"))
        expect(html).to include(%(href="##{prefix}-#{index}-whats-new-in-v20"))
      end
    end

    it "keeps the ids and links when embedded in an article" do
      article = create(
        :article,
        user: user,
        with_tags: false,
        with_main_image: false,
        body_markdown: "---\ntitle: TOC\npublished: true\n---\n\n{% agent_session #{toc_session.id} %}",
      )
      html = article.processed_html
      ids = html.scan(/<h2 id="(agent-session-[^"]+)"/).flatten
      hrefs = html.scan(/href="#(agent-session-[^"]+)"/).flatten

      expect(hrefs.size).to eq(4)
      expect(hrefs - ids).to be_empty
    end
  end
end
