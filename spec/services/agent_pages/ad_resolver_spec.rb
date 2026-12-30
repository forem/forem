require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AgentPages::AdResolver do
  before_all { RequestStore.clear! }

  let_it_be(:author, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: author, tags: "javascript, webdev", with_main_image: false)
  end
  let(:document) do
    AgentPages::Document.build(
      canonical_url: "https://dev.to#{article.path}",
      title: article.title,
      content_type: "article",
      body_markdown: "Paragraph 1.\n\nParagraph 2.",
      tags: article.cached_tag_list_array,
      article: article,
      published_at: article.published_at,
      updated_at: article.updated_at,
    )
  end

  let(:live_request) do
    ActionDispatch::TestRequest.create(
      "REQUEST_METHOD" => "GET",
      "PATH_INFO" => article.path,
      "HTTP_USER_AGENT" => "Mozilla/5.0 ChatGPT-User/1.0",
      "HTTP_X_FOREM_AGENT_CLIENT_IP" => "198.51.100.42",
      "HTTP_X_FOREM_AGENT_COUNTRY" => "US",
    )
  end

  let(:live_context) do
    Settings::General.agent_pages_enabled = true
    Settings::General.agent_pages_enabled_user_agents = %w[chatgpt-user]
    AgentPages::RequestContext.from_request(live_request, {})
  end

  before do
    Settings::General.where(var: Settings::General::GLOBAL_AGENT_PAGE_SETTINGS.keys.map(&:to_s)).delete_all
    Settings::General.clear_cache
    BillboardPlacementAreaConfig.bust_cache
  end

  describe "native Forem BillboardProvider" do
    let_it_be(:agent_billboard, refind: true) do
      create(
        :billboard,
        placement_area: "agent_post",
        type_of: "external",
        render_mode: "forem_markdown",
        tag_list: "javascript",
        approved: true,
        published: true,
        body_markdown: "Fast managed Postgres. [Docs](https://db.example.com/docs)",
      )
    end

    it "selects an eligible agent_post billboard and formats disclosure and ?bb attribution" do
      unit = described_class.call(document: document, context: live_context)

      expect(unit).to be_present
      expect(unit.source).to eq("billboard")
      expect(unit.billboard_id).to eq(agent_billboard.id)
      expect(unit.markdown).to start_with("**Sponsored:**\n\n")
      expect(unit.markdown).to include("https://db.example.com/docs?bb=#{agent_billboard.id}")
      expect(unit.headers["X-Forem-Agent-Billboard-Id"]).to eq(agent_billboard.id.to_s)
    end

    it "records a server-side impression event on live agent GET requests" do
      expect do
        described_class.call(document: document, context: live_context)
      end.to change(BillboardEvent, :count).by(1)

      event = BillboardEvent.last
      expect(event.billboard_id).to eq(agent_billboard.id)
      expect(event.category).to eq(BillboardEvent::CATEGORY_IMPRESSION)
      expect(event.context_type).to eq(BillboardEvent::CONTEXT_TYPE_ARTICLE)
      expect(event.article_id).to eq(article.id)
      expect(event.user_agent).to eq("Mozilla/5.0 ChatGPT-User/1.0")
    end

    it "does not duplicate disclosure when body_markdown already starts with Sponsored" do
      agent_billboard.update!(body_markdown: "Sponsored: Already disclosed. [Link](https://db.example.com)")

      unit = described_class.call(document: document, context: live_context)
      expect(unit.markdown).to eq("Sponsored: Already disclosed. [Link](https://db.example.com?bb=#{agent_billboard.id})")
    end

    it "does not record impressions during preview mode" do
      preview_context = AgentPages::RequestContext.from_request(live_request, { "agent_view" => "1" })

      expect do
        unit = described_class.call(document: document, context: preview_context)
        expect(unit&.billboard_id).to eq(agent_billboard.id)
      end.not_to change(BillboardEvent, :count)
    end

    it "respects author permit_adjacent_sponsors opt-out for external billboards" do
      article.user.setting.update!(permit_adjacent_sponsors: false)

      unit = described_class.call(document: document, context: live_context)
      expect(unit).to be_nil
    end

    it "skips all ad resolution for authorized fetcher requests" do
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("AGENT_PAGES_FETCHER_KEY").and_return("secret-fetcher-key")
      fetcher_req = ActionDispatch::TestRequest.create(
        "REQUEST_METHOD" => "GET",
        "PATH_INFO" => article.path,
        "HTTP_X_FOREM_AGENT_FETCHER_KEY" => "secret-fetcher-key",
      )
      fetcher_context = AgentPages::RequestContext.from_request(fetcher_req, {})

      expect(fetcher_context).to be_fetcher
      expect(described_class.call(document: document, context: fetcher_context)).to be_nil
    end

    it "allows admins to preview unapproved draft billboards via bb_test_id but blocks non-admins" do
      draft_bb = create(
        :billboard,
        placement_area: "agent_post",
        approved: false,
        published: false,
        body_markdown: "Sponsored: Draft creative.",
      )
      preview_context = AgentPages::RequestContext.from_request(live_request, { "agent_view" => "1" })

      non_admin_unit = described_class.call(
        document: document, context: preview_context, test_billboard_id: draft_bb.id.to_s, admin_viewer: false,
      )
      expect(non_admin_unit).to be_nil

      admin_unit = described_class.call(
        document: document, context: preview_context, test_billboard_id: draft_bb.id.to_s, admin_viewer: true,
      )
      expect(admin_unit&.billboard_id).to eq(draft_bb.id)
    end

    it "ignores test_billboard_id on live (non-preview) agent requests so targeting and opt-outs still apply" do
      other_bb = create(
        :billboard,
        placement_area: "agent_post",
        type_of: "external",
        approved: true,
        published: true,
        body_markdown: "Sponsored: Unrelated targeting creative.",
      )
      article.user.setting.update!(permit_adjacent_sponsors: false)

      unit = described_class.call(
        document: document,
        context: live_context,
        test_billboard_id: other_bb.id.to_s,
        admin_viewer: false,
      )

      expect(unit).to be_nil
    end

    it "keeps page-specific agent_page billboards off unrelated home, tag, and profile pages" do
      target_page = create(:page)
      page_billboard = create(
        :billboard,
        placement_area: "agent_page",
        type_of: "in_house",
        render_mode: "forem_markdown",
        page_id: target_page.id,
        approved: true,
        published: true,
        body_markdown: "Featured: Page-specific billboard.",
      )

      tag_doc = AgentPages::Document.build(
        canonical_url: "https://dev.to/t/ruby",
        title: "#ruby",
        content_type: "tag",
        body_markdown: "Tag list.",
        tags: %w[ruby],
      )
      home_doc = AgentPages::Document.build(
        canonical_url: "https://dev.to/",
        title: "Home",
        content_type: "feed",
        body_markdown: "Feed list.",
      )
      page_doc = AgentPages::Document.build(
        canonical_url: "https://dev.to/#{target_page.slug}",
        title: target_page.title,
        content_type: "page",
        body_markdown: "Page body.",
        page_record: target_page,
      )

      expect(described_class.call(document: tag_doc, context: live_context)).to be_nil
      expect(described_class.call(document: home_doc, context: live_context)).to be_nil
      expect(described_class.call(document: page_doc, context: live_context)&.billboard_id).to eq(page_billboard.id)
    end
  end

  describe "vendor-agnostic HttpDecisionProvider and fallback modes" do
    let(:decision_url) { "https://partner.example.com/v1/decision" }
    let(:confirm_url) { "https://partner.example.com/v1/confirm" }

    before do
      Settings::General.agent_pages_external_decision_url = decision_url
      Settings::General.agent_pages_external_confirm_url = confirm_url
      Settings::General.agent_pages_external_provider_name = "partner"
      allow(ApplicationConfig).to receive(:[]).and_call_original
      allow(ApplicationConfig).to receive(:[]).with("AGENT_PAGES_EXTERNAL_API_KEY").and_return("pub-key-123")
      allow(ApplicationConfig).to receive(:[]).with("AGENT_PAGES_EXTERNAL_API_AUTH_HEADER").and_return("x-partner-key")
    end

    it "returns the external ad unit and enqueues async confirmation on live GET" do
      Settings::General.agent_pages_ad_mode = "external_only"
      response_body = {
        decision_id: "dec_99",
        ad: {
          impression_id: "imp_42",
          format: "markdown",
          placement: "after_paragraph:1",
          content: "Sponsored: Partner Ad.\n\n- Fact. [Source](https://partner.example.com)"
        }
      }.to_json
      fake_response = instance_double(HTTParty::Response, code: 200, body: response_body)
      allow(SafeHttp).to receive(:post).and_return(fake_response)
      allow(AgentPages::ConfirmExternalImpressionWorker).to receive(:perform_async)

      unit = described_class.call(document: document, context: live_context)

      expect(unit.source).to eq("partner")
      expect(unit.decision_id).to eq("dec_99")
      expect(unit.impression_id).to eq("imp_42")
      expect(unit.placement).to eq("after_paragraph:1")
      expect(unit.markdown).to include("Partner Ad")
      expect(unit.headers).to include(
        "X-Forem-Agent-Ad-Source" => "partner",
        "X-Forem-Agent-Decision-Id" => "dec_99",
        "X-Forem-Agent-Impression-Id" => "imp_42",
      )
      expect(AgentPages::ConfirmExternalImpressionWorker).to have_received(:perform_async).with("imp_42")
    end

    it "fails open and falls back to native Forem Billboard on timeout in external_first mode" do
      Settings::General.agent_pages_ad_mode = "external_first"
      fallback_bb = create(
        :billboard,
        placement_area: "agent_post",
        approved: true,
        published: true,
        body_markdown: "Sponsored: Fallback Forem Billboard.",
      )
      allow(SafeHttp).to receive(:post).and_raise(Net::ReadTimeout)

      unit = described_class.call(document: document, context: live_context)

      expect(unit&.source).to eq("billboard")
      expect(unit&.billboard_id).to eq(fallback_bb.id)
    end

    it "returns nil when ad_mode is none" do
      Settings::General.agent_pages_ad_mode = "none"
      create(:billboard, placement_area: "agent_post", approved: true, published: true)

      expect(described_class.call(document: document, context: live_context)).to be_nil
    end
  end
end
