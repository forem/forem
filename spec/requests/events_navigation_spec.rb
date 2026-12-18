require "rails_helper"

RSpec.describe "Event discovery and navigation" do
  def document
    Nokogiri::HTML(response.body)
  end

  describe "My schedule" do
    let(:viewer) { create(:user) }
    let(:schedule_path) { events_path(filter: "mine") }

    it "lists only the viewer's live and upcoming signups across months", :aggregate_failures do
      live = create(:event, title: "Live workshop", start_time: 10.minutes.ago, end_time: 1.hour.from_now)
      later = create(:event, title: "Future meetup", type_of: :meetup, start_time: 2.months.from_now,
                             end_time: 2.months.from_now + 1.hour)
      ended = create(:event, title: "Past workshop", start_time: 2.hours.ago, end_time: 1.hour.ago)
      [later, ended, live, create(:event, :unpublished)].each do |event|
        create(:event_signup, event: event, user: viewer)
      end
      create(:event_signup, event: create(:event, title: "Someone else's meetup"))
      login_as(viewer)

      get events_path
      expect(document.at_css(%(a[href="#{schedule_path}"])).text).to include("My schedule")

      get schedule_path
      doc = document
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(doc.css(".event-card-title").map(&:text)).to eq([live.title, later.title])
      expect(doc.at_css('[aria-labelledby="live-section-heading"]').text).to include(live.title)
      expect(doc.at_css('[aria-labelledby="upcoming-section-heading"]').text).to include(later.title)
    end

    it "keeps a chosen session visible with its parent and a direct link", :aggregate_failures do
      summit = create(:event, type_of: :conference, title: "Summer summit")
      talk = create(:event, title: "Opening talk")
      create(:event_membership, parent_event: summit, child_event: talk)
      create(:event_signup, event: talk, user: viewer)
      login_as(viewer)

      get schedule_path
      doc = document
      expect(doc.css(".event-card-title").map(&:text)).to eq([talk.title])
      expect(doc.at_css(".event-card")["href"]).to eq(event_path(talk.event_name_slug, talk.event_variation_slug))
      expect(doc.at_css(".event-card__parent").text).to include(summit.title)
    end

    it "explains how to add events and keeps the locale on links back to discovery", :aggregate_failures do
      login_as(viewer)
      get events_path(locale: "fr", filter: "mine")

      doc = document
      expect(doc.at_css(".events-empty").text).to include(I18n.t("views.events.interest.join", locale: :fr))
      expect(doc.at_css(".events-empty a")["href"]).to eq(events_path(locale: "fr"))
      expect(doc.css(".events-results .crayons-tabs a").pluck("href")).to eq(
        [events_path(locale: "fr"), events_path(locale: "fr", filter: "mine")],
      )
    end

    it "retains the current event type and lets members open their full schedule", :aggregate_failures do
      create(:event_signup, event: create(:event, type_of: :conference), user: viewer)
      login_as(viewer)
      get meetups_path

      filtered_path = events_path(filter: "mine", type_of: "meetup")
      expect(document.css(".crayons-tabs a").pluck("href")).to include(filtered_path)

      get filtered_path
      doc = document
      expect(doc.at_css('.events-results .crayons-tabs a[aria-current="page"]')["href"]).to eq(filtered_path)
      expect(doc.at_css(".events-empty a")["href"]).to eq(schedule_path)
    end

    it "keeps the public directory for signed-out visitors following a schedule link", :aggregate_failures do
      event = create(:event)
      get schedule_path

      doc = document
      expect(doc.css(".event-card-title").map(&:text)).to eq([event.title])
      expect(doc.at_css(%(a[href="#{schedule_path}"]))).to be_nil
    end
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
