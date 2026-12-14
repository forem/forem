require "rails_helper"

RSpec.describe "Dashboard analytics shared ApexCharts runtime", :js do
  let(:user) { create(:user, :without_profile, profile_image: nil) }

  before do
    create(:article, user: user, with_tags: false, with_main_image: false)
    sign_in user
    visit dashboard_analytics_path
  end

  it "loads apexChartsRuntime.js once and renders dashboard charts and activity heatmap", :aggregate_failures do
    expect(page).to have_css(".apexcharts-canvas", minimum: 1)
    expect(page.evaluate_script("typeof window.Forem?.ApexCharts")).to eq("function")
    expect(
      page.evaluate_script(
        'document.querySelectorAll(\'script[data-apex-charts-runtime-bundle="true"]\').length',
      ),
    ).to eq(1)
  end
end
