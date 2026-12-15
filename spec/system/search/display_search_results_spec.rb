require "rails_helper"

RSpec.describe "Display search results", :js do
  let(:current_user) do
    create(:user, :without_profile, profile_image: nil, username: "ironman", name: "Iron Man")
  end
  let(:followed_user) { create(:user, :without_profile, username: "janedoe", name: "Jane Doe") }
  let(:follow_back_user) do
    create(:user, :without_profile, profile_image: nil, username: "doejane", name: "Doe Jane")
  end
  # Search uses the username for data-info.name, so a substring match would also select this button.
  let(:not_followed_user) do
    create(:user, :without_profile, profile_image: nil, username: "batman#{follow_back_user.id}", name: "Batman")
  end

  def expect_article_search_results(found_article_one, found_article_two, not_found_article)
    visit "/search?q=ruby&filters=class_name:Article"

    expect(page).to have_content(found_article_one.title)
    expect(page).to have_content(found_article_two.title)
    expect(page).to have_no_content(not_found_article.title)
    expect(find("#article-link-#{found_article_one.id}")["href"]).to include(found_article_one.path)
    expect(page).to have_no_css("button[data-reactable-id=\"#{found_article_one.id}\"]")
    expect(page).to have_content("5 min read")
    expect(find_link("#ruby")["href"]).to include("/t/ruby")
    expect(page).to have_content("3 reactions")
    expect(page).to have_content("2 comments", normalize_ws: true)
    expect(page).to have_no_content("0 reactions")
  end

  def expect_comment_search_snippet(query)
    visit "/search?q=#{CGI.escape(query)}&filters=class_name:Comment"

    expect(page.find(".crayons-story__snippet")["innerHTML"])
      .to eq("…<mark>marquee</mark>='<mark>alert</mark>(<mark>document.cookie</mark>)'&gt;<mark>XSS</mark>…")
  end

  def expect_signed_out_user_search_results
    visit "/search?q=jane&filters=class_name:User"

    expect(page).to have_content(followed_user.name)
    expect(page).to have_content(follow_back_user.name)
    expect(page).to have_no_content(current_user.name)
    expect(page).to have_no_content(not_followed_user.name)
    expect(find(:xpath, "//img[@alt='#{followed_user.username} profile']")["src"])
      .to include(followed_user.profile_image_90)
    follow_button_info = find("#article-#{followed_user.id} button.follow-action-button")["data-info"]
    expect(JSON.parse(follow_button_info)["id"]).to eq(followed_user.id)
  end

  def expect_signed_in_user_follow_buttons
    visit "/search?q=&filters=class_name:User"

    expect(page).to have_button(class: "follow-action-button", count: 4)
    edit_button_info = find_button(I18n.t("core.edit_profile"))["data-info"]
    expect(JSON.parse(edit_button_info)["id"]).to eq(current_user.id)

    following_button_info = find_button(I18n.t("core.following"))["data-info"]
    expect(JSON.parse(following_button_info)["id"]).to eq(followed_user.id)

    follow_button = find_button(I18n.t("core.follow"), exact: true)
    expect(JSON.parse(follow_button["data-info"])).to include(
      "id" => not_followed_user.id,
      "name" => include(follow_back_user.id.to_s),
    )

    follow_back_button = find_button(I18n.t("core.follow_back"), exact: true)
    expect(JSON.parse(follow_back_button["data-info"])["id"]).to eq(follow_back_user.id)

    # Regression from #14357: Follow-back button should toggle between "Following" and "Follow back"
    follow_back_button.click
    expect(follow_back_button).to have_content(I18n.t("core.following"))
    expect(follow_button).to have_content(I18n.t("core.follow"), exact: true)

    follow_back_button.click
    expect(follow_back_button).to have_content(I18n.t("core.follow_back"))
    expect(follow_button).to have_content(I18n.t("core.follow"), exact: true)
  end

  it "renders article, comment, and user search results with follow button states", :aggregate_failures do
    current_user.follow(followed_user)
    follow_back_user.follow(current_user)
    not_followed_user

    found_article_one = create(:article, user: current_user, with_tags: false, with_main_image: false)
    found_article_one.update_columns(
      cached_tag_list: "ruby",
      reading_time: 5,
      comments_count: 2,
      public_reactions_count: 3,
    )
    found_article_two = create(:article, user: current_user, with_tags: false, with_main_image: false)
    found_article_two.update_columns(
      body_markdown: "#{found_article_two.body_markdown} Ruby Tuesday",
      public_reactions_count: 0,
    )
    not_found_article = create(:article, user: current_user, with_tags: false, with_main_image: false)
    xss_query = "<marquee='alert(document.cookie)'>XSS"
    create(:comment, user: current_user, commentable: not_found_article, body_markdown: xss_query)

    expect_article_search_results(found_article_one, found_article_two, not_found_article)
    expect_comment_search_snippet(xss_query)
    expect_signed_out_user_search_results

    sign_in current_user
    expect_signed_in_user_follow_buttons
  end
end
