require "rails_helper"

RSpec.describe "Writing with the article composer", :js do
  let(:user) { create(:user, profile_image: nil, created_at: 1.week.ago) }

  before do
    user.setting.update!(editor_version: "v2")
    sign_in user
  end

  it "opens a fresh editor from the feed and recovers typing after Back and Forward", :aggregate_failures do
    visit root_path
    expect(page).to have_link(href: "/new")
    page.execute_script("window.oldFeedShell = true")
    first("a[href='/new']").click
    field = find("#article-form #article_body_markdown", wait: 20)
    expect(page.evaluate_script("!!window.oldFeedShell")).to be(false)
    expect(page).to have_css("#page-content-inner[data-internal-nav='false']")
    field.send_keys("Last keystroke")
    page.go_back
    expect(page).to have_current_path(root_path)
    page.go_forward
    expect(page).to have_field("article_body_markdown", with: "Last keystroke", wait: 20)
    expect(page).to have_css("#article-form", count: 1)
  end

  it "falls back to a document when an old shell preloads the editor", :aggregate_failures do
    visit root_path
    expect(page).to have_link(href: "/new")
    page.execute_script(<<~JS)
      window.oldFeedShell = true;
      (function() {
        const target = location.origin + '/new?prefill=An%20old%20link&tag=css#write';
        InstantClick.preload(target);
        InstantClick.display(target);
      })();
    JS
    expect(page).to have_field("article_body_markdown", with: "An old link", wait: 20)
    expect(page.evaluate_script("!!window.oldFeedShell")).to be(false)
    expect(page.evaluate_script("location.search + location.hash")).to eq("?prefill=An%20old%20link&tag=css#write")
  end

  it "reloads a browser history snapshot after switching accounts", :aggregate_failures do
    other_user = create(:user, profile_image: nil, created_at: 1.week.ago)
    other_user.setting.update!(editor_version: "v2")
    visit new_path
    find("#article-form #article_body_markdown", wait: 20).send_keys("First account draft")
    sign_in other_user
    page.execute_script('window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true }))')
    expect(page).to have_css("[data-editor-viewer-id='#{other_user.id}'] #article-form", wait: 20)
    expect(page).to have_field("article_body_markdown", with: "")
    sign_in user
    visit new_path
    expect(page).to have_field("article_body_markdown", with: "First account draft", wait: 20)
  end

  it "preserves the draft and organization across previews and saves without publishing", :aggregate_failures do
    organization = create(:organization)
    create(:organization_membership, user: user, organization: organization)
    visit new_path

    # Wait for the editable form, which replaces the initial server markup.
    find("#article-form #article_body_markdown", wait: 20)
    expect(page).to have_css("#article-form h1", text: "Create Post")
    select organization.name, from: "article_publish_under_org"
    fill_in "article-form-title", with: "A draft for the team"
    find_by_id("article_body_markdown").click
    expect(page).to have_css(".crayons-article-form__aside h2", text: "Formatting your post")
    fill_in "article_body_markdown", with: "Three **short** words"
    expect(page).to have_css("[data-text='Edit'][aria-current='page']")
    click_on "Preview"
    expect(page).to have_css(".crayons-article__body strong", text: "short")
    expect(page).to have_css("[data-text='Preview'][aria-current='page']")
    expect(page).to have_css(".crayons-article-form__aside h2", text: "Before you publish")
    click_on "Edit", exact: true
    expect(page).to have_field("article-form-title", with: "A draft for the team")
    expect(page).to have_field("article_body_markdown", with: "Three **short** words")
    expect(page).to have_select("article_publish_under_org", selected: organization.name)

    click_on "Save draft"
    expect(page).to have_text("Unpublished Post.")
    expect(user.articles.pluck(:title, :organization_id, :published))
      .to eq([["A draft for the team", organization.id, false]])
  end

  it "publishes the selected tags, disclosure and canonical URL", :aggregate_failures do
    allow(Settings::General).to receive(:enable_ai_disclosure).and_return(true)
    visit new_path
    expect(page).to have_css("#article-form #article-form-title")

    fill_in "article-form-title", with: "Working with CSS grids"
    find_by_id("tag-input").send_keys("css,")
    fill_in "article_body_markdown", with: "Start with the parent grid."
    find_by_id("post-ai-disclosure-btn").click
    choose "ai_disclosure_opt_some_ai"
    click_on "Done"
    find_by_id("post-options-btn").click
    fill_in "canonicalUrl", with: "https://example.com/css-grids"
    click_on "Done"
    expect(page).to have_css(".article-form-footer-pill", text: "Canonical")
    click_on "Publish", exact: true

    expect(page).to have_css("#article-body", text: "Start with the parent grid.")
    post = user.articles.sole
    expect(post).to be_published
    expect(post.tag_list).to contain_exactly("css")
    expect(post.ai_disclosure_level).to eq("some_ai")
    expect(post.canonical_url).to eq("https://example.com/css-grids")
  end

  it "keeps a small gap above the footer when typing and scrolling to the end", :aggregate_failures do
    visit new_path
    field = find("#article-form #article_body_markdown")
    field.send_keys("First line", *Array.new(32, :enter), "Last line")
    expect(field.value.lines.size).to eq(33)

    typing_gap, scrolled_gap = page.evaluate_script(<<~JS)
      (() => {
        const field = document.getElementById('article_body_markdown');
        const style = getComputedStyle(field);
        const content = document.getElementById('CreatePost_Content');
        const bottom = content.getBoundingClientRect().bottom;
        const textHeight = parseFloat(style.minHeight) - parseFloat(style.paddingBottom);
        const gap = () => (bottom - field.getBoundingClientRect().top - textHeight) / parseFloat(style.lineHeight);
        const typingGap = gap();
        content.scrollTop = content.scrollHeight;
        return [typingGap, gap()];
      })()
    JS
    expect(typing_gap).to be_between(0.25, 1).exclusive
    expect(scrolled_gap).to be_between(0.25, 1).exclusive
  end

  it "keeps the desktop guide open when switching from preview back to writing", :aggregate_failures do
    page.current_window.resize_to(1920, 1080)
    visit new_path
    fill_in "article_body_markdown", with: "A quick check"
    click_on "Preview"
    expect(page).to have_css(".crayons-article__body", text: "A quick check")
    within(".article-editor__reference") { click_on "Editor guide" }
    expect(page).to have_css("#editor-guide-close-btn:focus")
    click_on "Edit", exact: true
    expect(page).to have_field("article_body_markdown", with: "A quick check")
    expect(page).to have_css("#editor-guide-sidecar.editor-sidecar--open")
    find_by_id("editor-guide-close-btn").send_keys(:escape)
    expect(page).to have_css(".article-editor__reference [aria-controls='editor-guide-sidecar']:focus")
  ensure
    page.current_window.resize_to(1200, 800)
  end

  it "keeps questions editable across panels and sends only on request", :aggregate_failures do
    stub_const("AI_AVAILABLE", true)
    service = instance_double(Ai::EditorHelperService, generate_response: { response: "**Looks good**", history: [] })
    allow(Ai::EditorHelperService).to receive(:new).and_return(service)
    visit new_path
    fill_in "article_body_markdown", with: "Keep this draft"
    expect(page).to have_no_css(".editor-panel")
    find_by_id("editor-ai-toggle-btn").click
    click_on "Check my Markdown and embeds"
    expect(page).to have_field("ai-chat-input", with: "Check my Markdown and embeds")
    find("#editor-sidecar .editor-panel__switch").click
    expect(page).to have_no_css("#editor-sidecar")
    find("summary", text: "Formatting fixes").click
    expect(page).to have_text("three closing backticks")
    find("#editor-guide-sidecar .editor-panel__switch").click
    expect(service).not_to have_received(:generate_response)
    find_by_id("ai-chat-input").send_keys(" please", :enter)
    expect(page).to have_css(".message.ai strong", text: "Looks good")
    expect(service).to have_received(:generate_response).with("Check my Markdown and embeds please").once
    find_by_id("ai-chat-input").send_keys(:escape)
    expect(page).to have_css("#editor-ai-toggle-btn:focus")
    expect(page).to have_field("article_body_markdown", with: "Keep this draft")
    expect(user.articles).to be_empty
  end

  it "preserves the question for retry if the assistant fails" do
    stub_const("AI_AVAILABLE", true)
    service = instance_double(Ai::EditorHelperService)
    allow(Ai::EditorHelperService).to receive(:new).and_return(service)
    allow(service).to receive(:generate_response).and_raise(StandardError, "Service unavailable")
    visit new_path
    find_by_id("editor-ai-toggle-btn").click
    fill_in "ai-chat-input", with: "Is this link correct?"
    find_by_id("ai-chat-send").click
    expect(page).to have_css(".message.error", text: "Try sending your message again.")
    expect(page).to have_field("ai-chat-input", with: "Is this link correct?")
    expect(page).to have_css("#ai-chat-send:enabled")
  end

  it "keeps reference dialogs and formatting available when resizing across breakpoints", :aggregate_failures do
    page.current_window.resize_to(1440, 900)
    visit new_path
    fill_in "article_body_markdown", with: "Keep this draft"
    expect(page).to have_css(".editor-toolbar [aria-label='Heading']")
    within(".article-editor__reference") { click_on "Markdown" }
    expect(page).to have_css("[role='dialog'][aria-label='Markdown']")
    find(".reference-search input").send_keys("github", :enter)
    expect(page).to have_css(".reference-example code", text: "{% embed https://github.com/forem/forem %}")

    page.current_window.resize_to(390, 844)
    find("[role='dialog'] button[aria-label='Close']").click
    expect(page).to have_no_css(".editor-toolbar [aria-label='Heading']")
    find_by_id("overflow-menu-button").click
    expect(page).to have_css("#overflow-menu [aria-label='Heading']")
    find("#overflow-menu [aria-label='Help']").click
    within("#editor-reference-links") { click_on "Embeds & Liquid" }
    find(".reference-search input").send_keys("mermaid")
    expect(page).to have_css(".reference-example code", text: "flowchart LR")
    find("[role='dialog'] button[aria-label='Close']").click
    find_by_id("editor-guide-close-btn").click
    expect(page).to have_field("article_body_markdown", with: "Keep this draft")
    expect(user.articles).to be_empty
  ensure
    page.current_window.resize_to(1200, 800)
  end

  it "keeps publishing controls reachable on a narrow screen and saves a published edit", :aggregate_failures do
    article = create(:published_article, user: user, body_markdown: "Original text")
    page.current_window.resize_to(390, 844)
    visit "/#{user.username}/#{article.slug}/edit"

    expect(page).to have_css("#article-form h1", text: "Edit Post")
    expect(page).to have_no_css(".crayons-article-form__aside")
    fill_in "article_body_markdown", with: "Updated text"
    expect(page).to have_no_button("Save draft")
    expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")).to be(true)
    expect(page.evaluate_script("document.querySelector('#editor-actions').getBoundingClientRect().bottom"))
      .to be <= page.evaluate_script("window.innerHeight")

    click_on "Save changes"
    expect(page).to have_css("#article-body", text: "Updated text")
    expect(article.reload).to be_published
    expect(article.body_markdown.strip).to eq("Updated text")
  ensure
    page.current_window.resize_to(1200, 800)
  end
end
