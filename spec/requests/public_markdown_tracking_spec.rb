require "rails_helper"

RSpec.describe "Public Markdown page views and billboard impressions" do
  let(:claude_code) { "Claude-User (claude-code/2.1.355; +https://support.anthropic.com/)" }
  let(:gptbot) { "Mozilla/5.0 (compatible; GPTBot/1.4; +https://openai.com/gptbot)" }
  let(:article) { create(:published_article, tag_list: "") }
  let!(:billboard) { create_billboard("agent_post") }

  before do
    Settings::General.public_markdown_enabled = true
    allow_any_instance_of(AgentPages::PageViewRecorder).to receive(:rand).and_return(0) # rubocop:disable RSpec/AnyInstance
  end

  def create_billboard(area)
    create(:billboard, placement_area: area, approved: true, published: true, tag_list: "",
                       body_markdown: "Try it. [Visit](https://ad.example.com)")
  end

  def get_markdown(path, user_agent: claude_code, **params)
    get path, params: params, headers: { "User-Agent" => user_agent, "Accept" => "text/markdown" }
  end

  it "counts an article read by .md URL and by Accept header like an HTML visit", :aggregate_failures do
    ["#{article.path}.md", article.path].each do |path|
      sidekiq_perform_enqueued_jobs(only: Articles::UpdatePageViewsWorker) { get_markdown(path) }
      expect(response.media_type).to eq("text/markdown")
      expect(response.body).to include("https://ad.example.com?bb=#{billboard.id}")
    end

    expect(BillboardEvent.pluck(:display_ad_id, :category, :article_id, :user_agent))
      .to eq([[billboard.id, "impression", article.id, claude_code]] * 2)
    expect(PageView.pluck(:article_id, :user_id, :counts_for_number_of_views, :user_agent))
      .to eq([[article.id, nil, 10, claude_code]] * 2)
    expect(article.reload.page_views_count).to eq(20)

    Billboards::DataUpdateWorker.new.perform(billboard.id)
    expect(billboard.reload.impressions_count).to eq(2)
  end

  it "takes a billboard down once Markdown impressions reach its cap" do
    billboard.update!(max_impressions_count: 1)
    get_markdown(article.path)
    Billboards::DataUpdateWorker.new.perform(billboard.id)

    get_markdown(article.path)
    expect(response.body).not_to include("ad.example.com")
  end

  it "attributes other pages to the record their HTML page reports", :aggregate_failures do
    page = create(:page, slug: "tracked-page", is_top_level_path: true)
    page_billboard = create_billboard("agent_page")
    targeted_billboard = create_billboard("agent_page")
    targeted_billboard.update!(page_id: page.id)
    organization = create(:organization)

    { "/#{page.slug}" => [page, targeted_billboard],
      "/#{organization.slug}" => [organization, page_billboard] }.each do |path, (record, shown)|
      get path
      target = Nokogiri::HTML(response.body).at_css("#page-content-inner")
      expect([target["data-viewable-type"], target["data-viewable-id"]]).to eq([record.class.name, record.id.to_s])

      sidekiq_perform_enqueued_jobs(only: Articles::UpdatePageViewsWorker) { get_markdown("#{path}.md") }
      expect(PageView.last).to have_attributes(viewable: record, article_id: nil)
      expect(BillboardEvent.last.billboard_id).to eq(shown.id)
    end
  end

  it "records nothing and shows no billboard to crawlers", :aggregate_failures do
    expect { get_markdown(article.path, user_agent: gptbot) }.not_to change(BillboardEvent, :count)
    expect(response.media_type).to eq("text/markdown")
    expect(response.body).not_to include("ad.example.com")
    expect(Articles::UpdatePageViewsWorker.jobs).to be_empty
  end

  it "does not count HEAD requests, previews or missing pages", :aggregate_failures do
    path = article.path
    expect do
      head path, headers: { "User-Agent" => claude_code, "Accept" => "text/markdown" }
      expect(response.headers["X-Forem-Agent-Billboard-Id"]).to eq(billboard.id.to_s)
      get_markdown(path, agent_view: "md")
      expect(response.headers["X-Forem-Agent-Mode"]).to eq("preview")
      expect { get_markdown("/no-such-page-here.md") }.to raise_error(ActiveRecord::RecordNotFound)
    end.not_to change(BillboardEvent, :count)
    expect(Articles::UpdatePageViewsWorker.jobs).to be_empty
  end

  it "asks an external ad provider for a decision on GET but not on HEAD" do
    Settings::General.agent_pages_ad_mode = "external_only"
    Settings::General.agent_pages_external_decision_url = "https://ads.example.com/decision"
    allow(SafeHttp).to receive(:post)

    head article.path, headers: { "User-Agent" => claude_code, "Accept" => "text/markdown" }
    expect(SafeHttp).not_to have_received(:post)
    get_markdown(article.path)
    expect(SafeHttp).to have_received(:post).once
  end

  it "still serves the page when tracking fails" do
    allow(Articles::UpdatePageViewsWorker).to receive(:perform_async).and_raise(Redis::CannotConnectError)
    get_markdown(article.path)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(article.title)
  end

  context "with Google Analytics 4 configured" do
    let(:tracking_service) { instance_double(Ga::TrackingService, track_event: nil) }

    before do
      allow(Settings::General).to receive_messages(ga_analytics_4_id: "G-TEST", ga_api_secret: "secret")
      allow(Ga::TrackingService).to receive(:new).and_return(tracking_service)
    end

    it "sends every read, unsampled, marked as Markdown from one client", :aggregate_failures do
      allow_any_instance_of(AgentPages::PageViewRecorder).to receive(:rand).and_return(5) # rubocop:disable RSpec/AnyInstance
      sidekiq_perform_enqueued_jobs(only: Ga::TrackEventWorker) { 2.times { get_markdown(article.path) } }

      expect(Articles::UpdatePageViewsWorker.jobs).to be_empty
      expect(tracking_service).to have_received(:track_event).with(
        "page_view",
        hash_including("page_location" => a_string_ending_with(article.path), "page_title" => article.title,
                       "content_format" => "markdown"),
      ).twice
      client_ids = []
      expect(Ga::TrackingService).to have_received(:new).twice do |_id, _secret, client_id, **|
        client_ids << client_id
      end
      expect(client_ids.uniq.size).to eq(1)
      expect(client_ids.first).to match(Ga::FallbackPayload::CLIENT_ID_FORMAT)
    end

    it "does not report navigation within an organization's custom domain as an external referrer" do
      organization = create(:organization, custom_domain: "blog.example.org")
      post = create(:published_article, user: article.user, organization: organization, tag_list: "")
      FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor.new(organization))
      host! "blog.example.org"
      referrer = URL.url("/index.md", "blog.example.org")
      get "#{post.path}.md", headers: { "User-Agent" => claude_code, "Referer" => referrer }

      expect(response).to have_http_status(:ok)
      expect(Ga::TrackEventWorker.jobs.sole["args"].second).not_to have_key("page_referrer")
    end

    it "sends nothing where signed-out visitors must answer the cookie banner" do
      allow(Settings::General).to receive_messages(cookie_banner_user_context: "all",
                                                   coolie_banner_platform_context: "all")
      get_markdown(article.path)
      expect(Ga::TrackEventWorker.jobs).to be_empty
    end
  end
end
