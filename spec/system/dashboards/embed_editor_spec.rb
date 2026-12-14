require "rails_helper"

RSpec.describe "Embed editor", :js do
  let(:user) { create(:user, profile_image: nil) }

  before do
    FeatureFlag.enable(:user_embed_pages, FeatureFlag::Actor[user])
    sign_in user
  end

  after { FeatureFlag.disable(:user_embed_pages, FeatureFlag::Actor[user]) }

  it "previews the current source and saves twice without leaving the editor", :aggregate_failures do
    visit new_dashboard_embed_page_path
    click_on "clear-starter"
    expect(page).to have_field("user_embed_body_html", with: "")
    fill_in "page_title", with: "My Demo"
    expect(page).to have_field("page_slug_suffix", with: "my-demo")
    fill_in "user_embed_body_html", with: "<h1>Example</h1>"
    within_frame(find("[data-embed-preview-frame]")) { expect(page).to have_css("h1", text: "Example") }

    click_on "save-page"
    expect(page).to have_css("#save-status", text: I18n.t("views.embed_editor.saved"))
    embed = user.ordered_embed_pages.first
    expect(page).to have_current_path(edit_dashboard_embed_page_path(embed))
    expect(page).to have_css("#embed-tag code", text: "{% embed #{URL.url("/#{embed.slug}")} %}")
    expect(page).to have_button("copy-tag", disabled: false)

    fill_in "page_slug_suffix", with: "second-version"
    expect(page).to have_button("copy-tag", disabled: true)
    fill_in "user_embed_body_html", with: "<p>Updated</p>"
    click_on "save-page"
    expect(page).to have_css("#embed-tag code", text: "/embed/second-version")
    expect(user.ordered_embed_pages.count).to eq(1)
    expect(embed.reload.body_html).to eq("<p>Updated</p>")
  end

  it "keeps the source when a save fails and lets the author fix the slug", :aggregate_failures do
    create(:page, user: user, slug: "#{user.username}/embed/taken")
    visit new_dashboard_embed_page_path
    fill_in "page_title", with: "Taken"
    fill_in "user_embed_body_html", with: "<p>Keep this</p>"
    click_on "save-page"

    expect(page).to have_css("#save-error", text: /taken/i)
    expect(page).to have_field("user_embed_body_html", with: "<p>Keep this</p>")
    expect(page).to have_css("form[data-dirty=true]")
    fill_in "page_slug_suffix", with: "available"
    find_by_id("user_embed_body_html").send_keys([:control, "s"])
    expect(page).to have_css("#embed-tag code", text: "/embed/available")
    expect(page).to have_no_css("#save-error")
  end

  it "filters and switches pages, then previews at a fixed viewport width", :aggregate_failures do
    first = create(:page, user: user, title: "First", slug: "#{user.username}/embed/first")
    second = create(:page, user: user, title: "Second", slug: "#{user.username}/embed/second", body_html: "<b>Two</b>")

    visit edit_dashboard_embed_page_path(first)
    fill_in "filter", with: "second"
    expect(page).to have_no_link("First")
    click_on "Second"
    expect(page).to have_current_path(edit_dashboard_embed_page_path(second))
    expect(page).to have_field("user_embed_body_html", with: second.body_html)
    select "768 px", from: "width"
    expect(page).to have_css("#dimensions", text: "768 ×")
    within_frame(find("[data-embed-preview-frame]")) do
      expect(page).to have_css("b", text: "Two")
      expect(page.evaluate_script("window.innerWidth")).to eq(768)
    end
  end
end
