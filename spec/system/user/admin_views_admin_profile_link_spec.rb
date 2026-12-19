require "rails_helper"

RSpec.describe "Admin profile links and flagging in user context menus" do
  let(:user) { create(:user, profile_image: nil) }
  let(:admin_link_text) { "View Admin Profile" }
  let(:flag_text) { "Flag @#{user.username}" }

  it "hides flag and admin links from regular users", :aggregate_failures, :js do
    sign_in create(:user, :without_profile, profile_image: nil)

    visit user_profile_path(user.username)
    find_button(id: "user-profile-dropdown").click
    expect(page).to have_css("#user-profile-dropdownmenu")
    expect(page).to have_no_link(flag_text)
    expect(page).to have_no_link(admin_link_text)
  end

  context "when the profile owner has commented on their article" do
    let(:article) { create(:article, user: user, show_comments: true, with_tags: false, with_main_image: false) }
    let!(:comment) { create(:comment, commentable: article, user: user) }

    it "shows the admin profile link to admins on profile and comment menus", :aggregate_failures, :js do
      sign_in create(:user, :admin, :without_profile, profile_image: nil)

      visit user_profile_path(user.username)
      find_button(id: "user-profile-dropdown").click
      expect(page).to have_link(admin_link_text, href: admin_user_path(user))

      visit article.path
      find_button(id: "comment-dropdown-trigger-#{comment.id}").click
      expect(page).to have_link(admin_link_text, href: admin_user_path(user))
    end

    it "lets trusted users moderate comments and flag others without admin actions", :aggregate_failures, :js do
      trusted_user = create(:user, :trusted, profile_image: nil)
      sign_in trusted_user

      visit article.path
      find_button(id: "comment-dropdown-trigger-#{comment.id}").click
      expect(page).to have_link("Moderate")
      expect(page).to have_no_link(admin_link_text)

      visit user_profile_path(trusted_user.username)
      within(".profile-header__actions") { expect(page).to have_button(I18n.t("core.edit_profile")) }
      expect(page).to have_no_selector("#user-profile-dropdownmenu-flag-button", visible: :all)

      visit user_profile_path(user.username)
      find_button(id: "user-profile-dropdown").click
      expect(page).to have_link(flag_text, id: "user-profile-dropdownmenu-flag-button")
      expect(page).to have_no_link(admin_link_text)
      expect(page).to have_no_selector("#user-profile-dropdownmenu-spam-button", visible: :all)

      accept_confirm do
        click_on(id: "user-profile-dropdownmenu-flag-button")
      end
      expect(page).to have_link("Unflag @#{user.username}")
    end

    it "hides flag and admin links from guests on profile and comment menus", :aggregate_failures do
      visit user_profile_path(user.username)
      expect(page).to have_button(id: "user-profile-dropdown")
      expect(page).to have_no_css("#user-profile-dropdownmenu .admin-actions")
      expect(page).to have_no_link(admin_link_text)
      expect(page).to have_no_selector("#user-profile-dropdownmenu-flag-button")
      expect(page).to have_no_link(flag_text)

      visit article.path
      expect(page).to have_button(id: "comment-dropdown-trigger-#{comment.id}")
      expect(page).to have_link("Copy link")
      expect(page).to have_no_link(admin_link_text)
    end
  end
end
