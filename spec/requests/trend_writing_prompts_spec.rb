require "rails_helper"

RSpec.describe "Writing from a trend question" do
  let(:questions) { ["What changed?", "How do C++ & Rust compare?"] }
  let(:trend) { create(:trend, key_questions: questions) }

  def prompt_links
    Nokogiri::HTML(response.body).css("#trend-show-container aside a[href*='prefill=']")
  end

  %w[v1 v2].each do |version|
    it "preserves the chosen question and a hyphenated Subforem link in #{version}", :aggregate_failures do
      subforem = create(:subforem, domain: "one---two-----three.example.com")
      host! subforem.domain
      user = create(:user)
      user.setting.update!(editor_version: version)
      sign_in user

      get trending_path(trend.slug)
      links = prompt_links
      expect(links.size).to eq(2)
      expect(links.last["aria-label"]).to include(questions.last)
      expect(links.last["data-no-instant"]).to eq("true")

      expect { get links.last["href"] }.not_to change(Article, :count)
      editor = Nokogiri::HTML(response.body).at_css("main.article-editor")
      article = JSON.parse(editor["data-article"])
      expect(editor["data-version"]).to eq(version)
      expect(article["body_markdown"]).to start_with(version == "v1" ? "---\n" : "> ")

      rendered = ContentRenderer.new(article["body_markdown"], user: user).process_article
      preview = Nokogiri::HTML.fragment(rendered.processed_html)
      expect(preview.at_css("blockquote").text).to include(questions.last)
      expect(preview.text).not_to include(questions.first)
      source = URL.url(trending_path("id:#{trend.id}"), subforem)
      expect(preview.css("blockquote a").pluck("href")).to eq([source])
    end
  end

  it "keeps the citation's trend and locale after another trend reuses the slug" do
    get trending_path(trend.slug, locale: :fr)
    prefill = Rack::Utils.parse_query(URI.parse(prompt_links.first["href"]).query).fetch("prefill")
    html = ContentRenderer.new(prefill).process_article.processed_html
    citation = Nokogiri::HTML.fragment(html).at_css("blockquote a")["href"]

    original_name = trend.name
    trend.update!(name: "Renamed trend")
    create(:trend, name: original_name)
    get URI.parse(citation).request_uri

    expect(Nokogiri::HTML(response.body).at_css("#trend-show-container h1").text.strip).to eq(trend.name)
    expect(response.body).to include(I18n.t("trends.show.questions", locale: :fr))
    expect(response.headers["Surrogate-Key"]).to include(trend.record_key)
  end

  it "still resolves numeric slugs by name" do
    numeric = create(:trend, name: trend.id.to_s)
    get trending_path(numeric.slug)

    expect(response.headers["Surrogate-Key"]).to include(numeric.record_key)
  end

  it "sends guests through the existing sign-in prompt without loading the editor" do
    get trending_path(trend.slug)
    get prompt_links.first["href"]

    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css(".js-registration")).to be_present
    expect(response.body).not_to include("data-editor-viewer-id")
  end

  it "respects the post creation policy on restricted communities" do
    allow(Settings::General).to receive(:limit_post_creation_to_admins).and_return(true)
    get trending_path(trend.slug)

    expect(prompt_links.size).to eq(2)
    expect(prompt_links.pluck("class")).to all(include("js-policy-article-create", "hidden"))
  end

  %i[fr pt].each do |locale|
    it "uses the #{locale} locale for the action, editor and source link" do
      get trending_path(trend.slug, locale: locale)

      link = prompt_links.first
      uri = URI.parse(link["href"])
      prefill = Rack::Utils.parse_query(uri.query).fetch("prefill")
      expect(link.text.strip).to eq(I18n.t("trends.show.respond", locale: locale))
      expect(uri.path).to eq(new_path(locale: locale))
      expect(prefill).to include(I18n.t("trends.show.source", locale: locale))
      expect(prefill).to include(trending_path("id:#{trend.id}", locale: locale))
    end
  end

  it "omits the section when no questions have text" do
    trend.update!(key_questions: [nil, " "])
    get trending_path(trend.slug)

    expect(response.body).not_to include(I18n.t("trends.show.questions"))
    expect(prompt_links).to be_empty
  end

  it "renders the trend without shortcuts when generated questions are nested arrays" do
    trend.update!(key_questions: [["First question?"], ["Second question?"]])
    get trending_path(trend.reload.slug)

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(I18n.t("trends.show.questions"))
    expect(prompt_links).to be_empty
  end

  it "keeps oversized prompts and embedded markup readable without importing them into a post" do
    prompts = ["{% tag ruby %}", "--- published: true", "[visit](https://example.com)", "é" * 400]
    trend.update!(key_questions: prompts)
    get trending_path(trend.slug)

    expect(Nokogiri::HTML(response.body).at_css(".trend-analysis-sticky").text).to include(*prompts)
    expect(prompt_links).to be_empty
  end

  it "displays entity-encoded Liquid without offering to import it into a post" do
    encoded = [
      "What does &#123;% tag ruby %&#125; do?",
      "&#x007B;% tag ruby %&#x7D;",
      "&lbrace;% tag ruby %&rbrace;",
      "&lcub;% tag ruby %&rcub;",
    ]
    trend.update!(key_questions: [*encoded, questions.last])
    get trending_path(trend.slug)

    expect(Nokogiri::HTML(response.body).at_css(".trend-analysis-sticky").text).to include(*encoded)
    expect(prompt_links.pluck("aria-label")).to contain_exactly(include(questions.last))
  end

  it "leaves fences and bare web addresses on the page without affecting other questions" do
    unsafe = ["  ~~~\nWhy?", "\t```ruby", "What changed at www.example.com?"]
    trend.update!(key_questions: [*unsafe, questions.first])
    get trending_path(trend.slug)

    expect(Nokogiri::HTML(response.body).at_css(".trend-analysis-sticky").text).to include(*unsafe)
    expect(prompt_links.size).to eq(1)
    expect(prompt_links.first["aria-label"]).to include(questions.first)
  end
end
