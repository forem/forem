require "rails_helper"

RSpec.describe "Admin member manager filters modal", :js do
  let(:admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }

  before do
    sign_in admin
    visit admin_users_path
  end

  it "lazy-loads filtersModal.js on click and opens the filter sheet with DateRangePicker", :aggregate_failures do
    expect(page).to have_css(".js-open-filter-modal-btn")
    expect(page.evaluate_script("typeof window.Forem?.openAdminUsersFiltersModal")).to eq("undefined")

    find(".js-open-filter-modal-btn").click

    expect(page).to have_css("#window-modal .js-clear-all-filters-btn")
    expect(page).to have_css("#window-modal #joining_start", visible: :all)
    expect(page).to have_css("#window-modal #joining_end", visible: :all)
    expect(page.evaluate_script("typeof window.Forem?.openAdminUsersFiltersModal")).to eq("function")

    find("#window-modal .js-filter-modal-cancel-btn").click
    expect(page).to have_no_css("#window-modal .js-clear-all-filters-btn")
  end
end
