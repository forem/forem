require "rails_helper"

RSpec.describe "Admin selects a billboard audience", :js do
  it "keeps a selected audience visible and applied when changing the display group" do
    operator = create(:user, :super_admin, :without_profile, profile_image: nil)
    segment = create(:audience_segment, name: "Workshop", review_state: :draft)
    segment.segmented_users.create!(user: operator)
    segment.approve!(review_token: segment.reload.review_token)
    billboard = create(:billboard, display_to: :logged_in)
    sign_in operator

    visit edit_admin_billboard_path(billboard)
    select "Workshop (1 member)", from: "Users in segment:"
    choose "Only logged out users"
    expect(page).to have_select("Users in segment:", selected: "Workshop (1 member)")
    choose "All users"
    click_on "Update Billboard"

    expect(page).to have_text("Billboard has been updated!")
    expect(page).to have_select("Users in segment:", selected: "Workshop (1 member)")
    expect(billboard.reload).to have_attributes(display_to: "all", audience_segment_id: segment.id)
  end
end
