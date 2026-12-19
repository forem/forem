require "rails_helper"

RSpec.describe "Editing with an editor", :js do
  let(:template) { file_fixture("article_published.txt").read }
  let(:user) { create(:user, profile_image: nil, created_at: 1.week.ago) }
  let(:article) { create(:article, user: user, body_markdown: template, with_tags: false, with_main_image: false) }
  let(:rate_limit_checker) { RateLimitChecker.new(user) }

  before do
    allow(Settings::General).to receive_messages(
      main_social_image: "https://dummyimage.com/800x600.jpg",
      logo_png: "https://dummyimage.com/800x600.png",
      mascot_image_url: "https://dummyimage.com/800x600.jpg",
      suggested_tags: "coding, beginners",
    )
    sign_in user
  end

  it "shows a rate limit warning, previews and saves edits, and unpublishes the post", :aggregate_failures do
    allow(RateLimitChecker).to receive(:new).and_return(rate_limit_checker)
    allow(rate_limit_checker).to receive(:limit_by_action).and_call_original
    allow(rate_limit_checker).to receive(:limit_by_action).with(:article_update).and_return(true)

    edit_path = "/#{user.username}/#{article.slug}/edit"
    visit edit_path
    expect(page).to have_css("body[data-loaded='true']")

    click_on "Save changes"
    expect(page).to have_text("Rate limit reached")

    allow(rate_limit_checker).to receive(:limit_by_action).with(:article_update).and_return(false)
    fill_in "article_body_markdown", with: template.gsub("Suspendisse", "Yooo")

    click_on("Preview")
    expect(page).to have_css(".crayons-article__body", text: "Yooo")

    click_on("Save changes")
    expect(page).to have_css("#article-body", text: "Yooo")
    expect(page).to have_no_text("Unpublished Post.")

    visit edit_path
    expect(page).to have_css("body[data-loaded='true']")
    fill_in "article_body_markdown", with: template.gsub("true", "false")
    click_on("Save changes")
    expect(page).to have_text("Unpublished Post.")
  end
end
