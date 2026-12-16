require "rails_helper"

RSpec.describe "Event schedule", :js do
  it "filters sessions by track and updates the count without leaving empty days", :aggregate_failures do
    conference = create(:event, type_of: :conference, primary_stream_url: nil, body_markdown: "## Venue")
    %w[Engineering Community].each_with_index do |role, index|
      start = (index + 1).days.from_now
      session = create(:event, title: "#{role} panel", start_time: start, end_time: start + 1.hour,
                               primary_stream_url: nil)
      create(:event_membership, parent_event: conference, child_event: session, role: role)
    end

    visit event_path(conference.event_name_slug, conference.event_variation_slug)

    expect(page).to have_css('h2 a[name="venue"]:not([href])', visible: :all)
    within "#event-schedule" do
      click_on "Engineering"
      expect(page).to have_css('[aria-pressed="true"]', text: "Engineering")
      expect(page).to have_css("[data-schedule-count]", text: "1")
      expect(page).to have_css("[data-schedule-day-block]", count: 1)
      expect(page).to have_link("Engineering panel")
      expect(page).to have_no_link("Community panel")

      click_on "All Tracks"
      expect(page).to have_css("[data-schedule-count]", text: "2")
      expect(page).to have_css("[data-schedule-day-block]", count: 2)
      expect(page).to have_link("Community panel")
    end
  end
end
