require "rails_helper"

RSpec.describe "Event discovery and navigation" do
  def document
    Nokogiri::HTML(response.body)
  end

  it "surfaces a parent with a live session once, ahead of the upcoming list", :aggregate_failures do
    summit = create(:event, type_of: :conference, title: "Summit")
    keynote = create(:event, title: "Keynote", start_time: 10.minutes.ago, end_time: 20.minutes.from_now)
    create(:event_membership, parent_event: summit, child_event: keynote)
    meetup = create(:event, type_of: :meetup, title: "Future meetup")

    get events_path

    doc = document
    expect(doc.css(".event-card-title").map(&:text)).to eq([summit.title, meetup.title])
    expect(doc.at_css('[aria-labelledby="live-section-heading"]').text).to include(keynote.title)
    expect(doc.at_css('[aria-labelledby="upcoming-section-heading"]').text).to include(meetup.title)
  end

  it "links the entire row to a delegated page and dates it in the event's time zone", :aggregate_failures do
    page = create(:page, slug: "remote-meetup")
    start = Time.utc(Time.current.year + 1, 3, 2, 1)
    create(:event, page: page, delegate_to_page: true, type_of: :meetup, data: { "time_zone" => "America/Toronto" },
                   start_time: start, end_time: start + 1.hour)

    get meetups_path

    row = document.at_css(".event-card")
    expect(row["href"]).to eq(page.path)
    expect(row.at_css("time strong").text).to eq("1")
    expect(row.at_css("time")["datetime"]).to eq(start.in_time_zone("America/Toronto").iso8601)
  end

  it "keeps the active type across views and the normalized dates across calendar filters", :aggregate_failures do
    get conferences_path
    expect(document.at_css(".events-view a:last-child")["href"]).to eq(calendar_path(type_of: "conference"))

    get calendar_path(type_of: "conference", start: "2027-05-21", end: "2027-05-06", month: "2027-06")

    doc = document
    expect(doc.at_css(".events-view a:first-child")["href"]).to eq(conferences_path)
    expect(doc.at_css(".events-types a[aria-current]")["href"]).to include("type_of=conference")
    expected = calendar_path(type_of: "meetup", start: "2027-05-06", end: "2027-05-21", month: "2027-06")
    expect(doc.css(".events-types a").pluck("href")).to include(expected)
    expect(doc.at_css("#calendar-start")["value"]).to eq("2027-05-06")
  end

  it "uses the default view and validated dates for the type switcher on malformed requests" do
    get calendar_path(type_of: "unknown", start: "9999-12-31", month: "bad-month")

    links = document.css(".events-types a, .events-view a").pluck("href").join(" ")
    expect(links).not_to include("unknown", "9999", "bad-month")
  end

  it "keeps a single signup and calendar action on a gathering with a stream", :aggregate_failures do
    viewer = create(:user)
    registration = "https://example.org/register"
    meetup = create(:event, type_of: :meetup, data: { "registration_url" => registration })
    create(:event_signup, event: meetup, user: viewer)
    login_as(viewer)

    get event_path(meetup.event_name_slug, meetup.event_variation_slug)

    doc = document
    expect(doc.css("[data-event-signup-button]").pluck("aria-pressed")).to eq(["true"])
    expect(doc.css('a[href*="calendar.google.com"]').size).to eq(1)
    expect(doc.at_css(".event-overview__actions a")["href"]).to eq(registration)
    expect(doc.at_css(".stream-stage")).to be_present
    expect(doc.at_css('#page-content link[href*="events_page"]')).to be_present
  end

  it "omits the player for a takeover without a broadcast but keeps the livestream waiting room", :aggregate_failures do
    event = create(:event, :takeover, primary_stream_url: nil)
    path = event_path(event.event_name_slug, event.event_variation_slug)

    get path
    expect(document.at_css(".stream-stage")).to be_nil
    expect(document.at_css(".event-overview [data-event-signup-button]")).to be_present

    event.update!(type_of: :live_stream)
    get path
    expect(document.at_css(".stream-stage [data-event-signup-button]")).to be_present
  end
end
