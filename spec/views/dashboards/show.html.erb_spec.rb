require "rails_helper"

RSpec.describe "dashboards/show" do
  before do
    stub_template "dashboards/_header_and_action.html.erb" => ""
    assign(:articles, [])
    assign(:show_archived, true)
  end

  Constants::Settings::UserExperience::SUPPORTED_LOCALES.each_key do |language|
    it "renders localized placeholders and an empty archive in #{language}", :aggregate_failures do
      I18n.with_locale(language) do
        render
        html = Nokogiri::HTML.fragment(rendered)
        expect(html.at_css(".dashboard-empty").text).to include(I18n.t!("views.dashboard.posts.empty_archive"))
        expect(html.at_css("[data-dashboard-summary]")["aria-busy"]).to eq("true")
        expect(html.css("button[data-metric][disabled]").size).to eq(3)
        %w[reactions comments views].each do |metric|
          card = html.at_css("[data-metric='#{metric}']")
          expect(card.at_css("strong").text).to eq("—")
          expect(card.text).to include(I18n.t!("views.dashboard.summary.#{metric}"))
          expect(card.at_css("#compare-#{metric}").text).to eq(I18n.t!("views.dashboard.compare.#{metric}"))
        end
      end
    end
  end
end
