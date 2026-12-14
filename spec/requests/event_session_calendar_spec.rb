require "rails_helper"

RSpec.describe "Session calendar downloads" do
  let(:conference) { create(:event, type_of: :conference, start_time: 1.day.ago, end_time: 2.days.from_now) }

  def schedule_for(*sessions)
    sessions.each { |session| create(:event_membership, parent_event: conference, child_event: session) }
    get conference.path
    Nokogiri::HTML(response.body).at_css("#event-schedule")
  end

  def calendar_from(link)
    Base64.strict_decode64(link["href"].split(",", 2).last).force_encoding("UTF-8")
  end

  it "lets a visitor save just the session, including its UTC times and return link", :aggregate_failures do
    start_time = Time.iso8601("2026-06-12T05:00:00+05:30")
    Timecop.freeze(start_time - 1.hour) do
      talk = create(:event, title: "Designing for everyone", start_time: start_time, end_time: start_time + 1.hour)
      link = schedule_for(talk).at_css("a[download]")

      expect(link["download"]).to eq("#{talk.event_name_slug}-#{talk.event_variation_slug}.ics")
      expect(link["aria-label"]).to include(link.text.strip, talk.title)
      expect(link["href"]).to start_with("data:text/calendar;charset=utf-8;base64,")
      calendar = calendar_from(link).gsub("\r\n ", "")
      expect(calendar).to start_with("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n")
      expect(calendar).to end_with("END:VEVENT\r\nEND:VCALENDAR\r\n")
      expect(calendar.split("\r\n")).to include(
        "BEGIN:VEVENT", "UID:event-#{talk.id}@#{URL.domain}", "DTSTAMP:20260611T223000Z",
        "DTSTART:20260611T233000Z", "DTEND:20260612T003000Z", "SUMMARY:#{talk.title}",
        "URL:#{URL.url(talk.path)}", "DESCRIPTION:#{URL.url(talk.path)}"
      )
      expect(calendar).not_to include("LOCATION:")
    end
  end

  it "allows a session with just a start instant and no venue data" do
    instant = 1.hour.from_now
    talk = create(:event, start_time: instant, end_time: instant, data: nil, primary_stream_url: nil)
    calendar = calendar_from(schedule_for(talk).at_css("a[download]"))

    expect(calendar).to include("DTSTART:#{instant.utc.strftime('%Y%m%dT%H%M%SZ')}")
    expect(calendar).not_to include("DTEND:")
    expect(calendar).not_to include("LOCATION:")
  end

  it "preserves long multilingual titles and keeps punctuation and newlines inside fields", :aggregate_failures do
    title = "Café #{'🎙' * 25}"
    talk = create(:event, title: title, data: { "location" => "Hall A, B; C\\D\r\nBEGIN:VALARM" })
    calendar = calendar_from(schedule_for(talk).at_css("a[download]"))

    expect(calendar).to be_valid_encoding
    expect(calendar.split("\r\n").map(&:bytesize)).to all(be <= 75)
    expect(calendar.gsub("\r\n ", "").split("\r\n")).to include(
      "SUMMARY:#{title}", "LOCATION:Hall A\\, B\\; C\\\\D\\nBEGIN:VALARM"
    )
    expect(calendar).not_to include("\r\nBEGIN:VALARM")
  end

  it "uses the same delegated page as the session title for live sessions" do
    page = create(:page, slug: "live-workshop")
    live = create(:event, start_time: 5.minutes.ago, end_time: 1.hour.from_now, delegate_to_page: true, page: page)
    link = schedule_for(live).at_css('[data-schedule-group="live"] a[download]')

    expect(calendar_from(link)).to include("URL:#{URL.url(page.path)}\r\n")
  end

  it "omits downloads for completed sessions and drafts even in an admin preview" do
    login_as(create(:user, :super_admin))
    past = create(:event, title: "Past session", start_time: 2.hours.ago, end_time: 1.hour.ago)
    draft = create(:event, :unpublished, title: "Draft session")
    schedule = schedule_for(past, draft)

    expect(schedule.text).to include(past.title, draft.title)
    expect(schedule.css("a[download]")).to be_empty
  end
end
