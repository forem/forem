require "rails_helper"

RSpec.describe "dashboards/show" do
  before do
    stub_template "dashboards/_header_and_action.html.erb" => ""
    assign(:articles, [])
    assign(:show_archived, true)
  end

  Constants::Settings::UserExperience::SUPPORTED_LOCALES.each_key do |language|
    it "renders localized analytics links and an empty archive in #{language}", :aggregate_failures do
      I18n.with_locale(language) do
        render
        html = Nokogiri::HTML.fragment(rendered)
        expect(html.at_css(".dashboard-empty").text).to include(I18n.t!("views.dashboard.posts.empty_archive"))
        expect(html.at_css("[data-dashboard-summary]")["aria-busy"]).to eq("true")
        expect(html.css("a[data-metric][href='#{dashboard_analytics_path}']").size).to eq(3)
        expect(html.at_css("[data-dashboard-comparison]")).to be_nil
        %w[reactions comments views].each do |metric|
          card = html.at_css("a[data-metric='#{metric}']")
          expect(card["title"]).to eq(I18n.t!("views.dashboard.actions.analytics"))
          expect(card.at_css("strong").text).to eq("—")
          expect(card.text).to include(I18n.t!("views.dashboard.summary.#{metric}"))
        end
      end
    end
  end

  it "links metric cards to organization analytics when viewing an organization dashboard", :aggregate_failures do
    organization = build_stubbed(:organization, name: "Forem Team")
    assign(:organization, organization)

    render
    html = Nokogiri::HTML.fragment(rendered)
    cards = html.css("a[data-metric]")
    expect(cards.size).to eq(3)
    expect(cards.pluck("href").uniq).to eq([dashboard_analytics_org_path(organization.id)])
    expect(cards.pluck("title").uniq).to eq([I18n.t!("views.dashboard.actions.for_org", org: organization.name)])
  end

  it "renders non-link metric cards when an admin views another user's dashboard", :aggregate_failures do
    admin = build_stubbed(:user, :super_admin)
    other_user = build_stubbed(:user)
    without_partial_double_verification { allow(view).to receive(:current_user).and_return(admin) }
    assign(:user, other_user)

    render
    html = Nokogiri::HTML.fragment(rendered)
    expect(html.css("a[data-metric]")).to be_empty
    expect(html.css("div[data-metric]").size).to eq(3)
  end
end
