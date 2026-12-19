require "rails_helper"

RSpec.describe "Settings save footer", :js do
  it "becomes sticky after changing the username or selecting a theme", :aggregate_failures do
    sign_in create(:user)
    unsaved = I18n.t("views.settings.navigation.unsaved")

    visit user_settings_path(:profile)
    expect(page).to have_no_css(".sticky")
    fill_in "user[username]", with: "sloan"
    find_field(id: "user[username]").send_keys(:tab)
    expect(page).to have_css(".save-footer.sticky", text: unsaved)

    visit user_settings_path(:customization)
    expect(page).to have_no_css(".sticky")
    choose("Dark Theme")
    expect(page).to have_css(".save-footer.sticky", text: unsaved)
  end
end
