require "rails_helper"

RSpec.describe "Embed editor", :js do
  let(:user) { create(:user, profile_image: nil) }

  before do
    FeatureFlag.enable(:user_embed_pages, FeatureFlag::Actor[user])
    sign_in user
  end

  after { FeatureFlag.disable(:user_embed_pages, FeatureFlag::Actor[user]) }

  it "saves edits in place, recovers from a duplicate slug and switches pages for a fixed-width preview",
     :aggregate_failures do
    visit new_dashboard_embed_page_path
    click_on "clear-starter"
    expect(page).to have_field("user_embed_body_html", with: "")
    fill_in "user_embed_body_html", with: "<h1>Example</h1>"
    fill_in "page_title", with: "My Demo"
    expect(page).to have_field("page_slug_suffix", with: "my-demo")

    # Wait for the live preview to replace the starter document before entering the frame.
    within_frame(find('[data-embed-preview-frame][srcdoc*="<h1>Example</h1>"]')) do
      expect(page).to have_css("h1", text: "Example")
    end

    click_on "save-page"
    expect(page).to have_css("#save-status", text: I18n.t("views.embed_editor.saved"))
    first = user.ordered_embed_pages.first
    expect(page).to have_current_path(edit_dashboard_embed_page_path(first))
    expect(page).to have_css("#embed-tag code", text: "{% embed #{URL.url("/#{first.slug}")} %}")
    expect(page).to have_button("copy-tag", disabled: false)

    fill_in "page_slug_suffix", with: "second-version"
    expect(page).to have_button("copy-tag", disabled: true)
    fill_in "user_embed_body_html", with: "<p>Updated</p>"
    click_on "save-page"
    expect(page).to have_css("#embed-tag code", text: "/embed/second-version")
    expect(user.ordered_embed_pages.count).to eq(1)
    expect(first.reload.body_html).to eq("<p>Updated</p>")

    # The new title generates the slug just saved on the first page.
    visit new_dashboard_embed_page_path
    fill_in "page_title", with: "Second Version"
    expect(page).to have_field("page_slug_suffix", with: "second-version")
    second_source = "<p>Keep this</p><b>Two</b>"
    fill_in "user_embed_body_html", with: second_source
    click_on "save-page"

    expect(page).to have_css("#save-error", text: /taken/i)
    expect(page).to have_field("user_embed_body_html", with: second_source)
    expect(page).to have_css("form[data-dirty=true]")
    expect(user.ordered_embed_pages.count).to eq(1)

    fill_in "page_slug_suffix", with: "available"
    find_by_id("user_embed_body_html").send_keys([:control, "s"])
    expect(page).to have_css("#embed-tag code", text: "/embed/available")
    expect(page).to have_no_css("#save-error")
    second = user.ordered_embed_pages.where.not(id: first.id).sole
    expect(second.body_html).to eq(second_source)

    visit edit_dashboard_embed_page_path(first)
    expect(page).to have_link("My Demo")
    fill_in "filter", with: "second version"
    expect(page).to have_no_link("My Demo")
    click_on "Second Version"
    expect(page).to have_current_path(edit_dashboard_embed_page_path(second))
    expect(page).to have_field("user_embed_body_html", with: second.body_html)
    select "768 px", from: "width"
    expect(page).to have_css("#dimensions", text: "768 ×")
    within_frame(find("[data-embed-preview-frame][srcdoc]")) do
      expect(page).to have_css("b", text: "Two")
      expect(page.evaluate_script("window.innerWidth")).to eq(768)
    end
  end
end
