require "rails_helper"

RSpec.describe "Using the editor" do
  let(:user) { create(:user, profile_image: nil) }

  before do
    sign_in user
  end

  def visit_editor
    visit "/new"
    expect(page).to have_css("body[data-loaded='true']")
  end

  describe "Submitting an article with v1 editor", :js do
    let(:template) { Rails.root.join("spec/support/fixtures/sample_article.txt").read }
    let(:rich_template) { Rails.root.join("spec/support/fixtures/sample_article_template_spec.txt").read }

    before { user.setting.update!(editor_version: "v1") }

    def replace_markdown(content)
      # Cuprite's fill_in runs textarea resizing and autocomplete on every character.
      # Send each fixture in one command and let Chromium dispatch native input events.
      within("#article-form") do
        find_field("article_body_markdown").execute_script("this.focus(); this.select()")
        page.driver.browser.page.command("Input.insertText", text: content)
        expect(page).to have_field("article_body_markdown", with: content)
      end
    end

    it "previews and submits an article with rich content", :aggregate_failures, :cloudinary do
      visit_editor
      replace_markdown(rich_template)
      page.execute_script("window.scrollTo(0, -100000)")
      click_on "Preview"

      preview_body = find("div.crayons-article__body")["innerHTML"]
      preview_body.gsub!(%r{"https://res\.cloudinary\.com/.{1,}"}, "cloudinary_link")

      # TODO: Convert this to an E2E test?
      # rubocop:disable Style/StringLiterals
      expect(preview_body).to include('<a name="multiword-heading-with-weird-punctuampation"')
        .and include('<a name="emoji-heading"')
        .and include('<blockquote>')
        .and include('Format: <a href=cloudinary_link></a>')

      click_on "Save changes"
      article_body = find(:xpath, "//div[@id='article-body']")["innerHTML"]
      article_body.gsub!(%r{"https://res\.cloudinary\.com/.{1,}"}, "cloudinary_link")

      expect(article_body).to include('<a name="multiword-heading-with-weird-punctuampation"')
        .and include('<a name="emoji-heading"')
        .and include('<blockquote>')
        .and include('Format: <a href=cloudinary_link></a>')
      # rubocop:enable Style/StringLiterals
      expect(user.articles.sole).not_to be_published
    end

    it "shows a blank-title error and publishes once a valid title is provided", :aggregate_failures do
      visit_editor
      replace_markdown(template.sub("Sample Article", ""))
      click_on "Save changes"
      expect(page).to have_text(/title: can't be blank/)
      expect(user.articles.count).to eq(0)

      replace_markdown(template.sub("published: false", "published: true"))
      click_on "Save changes"
      expect(page).to have_text("Sample Article")
      expect(page).to have_text("Suspendisse ac lobortis velit")
      expect(page).to have_link(text: "test", href: "/t/test")
      expect(user.articles.sole).to be_published
    end
  end

  describe "using v2 editor", :js do
    it "renders community branding, toggles the writing assistant, and publishes an article", :aggregate_failures do
      stub_const("AI_AVAILABLE", true)
      visit_editor

      expect(page).to have_css(".site-logo")
      within(".truncate-at-2") do
        expect(page).to have_text(Settings::Community.community_name)
      end

      expect(page).to have_css("#editor-ai-toggle-btn")
      find_by_id("editor-ai-toggle-btn").click

      expect(page).to have_css("#editor-sidecar.editor-sidecar--open", visible: :visible)

      within("#editor-sidecar") do
        expect(page).to have_css("h2", text: "Assistant")
        expect(page).to have_text("writing guidelines for #{Settings::Community.community_name}.")
        expect(page).to have_css("#ai-chat-send[aria-label='Send message']:disabled")
      end

      find_by_id("editor-ai-close-btn").click

      within "form#article-form" do
        fill_in "article-form-title", with: "This is a <span> test"
        find_by_id("tag-input").native.send_keys("what", :return)
        fill_in "article_body_markdown", with: "Hello"
      end
      click_on "Publish"
      expect(page).to have_xpath("//div[@class='crayons-article__header__meta']//h1")
      expect(page).to have_text("Hello")
      expect(page).to have_link("what", href: "/t/what")
    end
  end
end
