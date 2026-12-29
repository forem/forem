require "rails_helper"

RSpec.describe "Calendar" do
  describe "GET /calendar" do
    it "renders successfully and lists published events in the current month", :aggregate_failures do
      this_month_event = create(:event, title: "This Month Event", published: true,
                                        start_time: Time.zone.today.beginning_of_month + 9.hours,
                                        end_time: Time.zone.today.beginning_of_month + 11.hours)
      draft_event = create(:event, title: "Secret Draft", published: false,
                                   start_time: Time.zone.today.beginning_of_month + 9.hours,
                                   end_time: Time.zone.today.beginning_of_month + 11.hours)
      get calendar_path

      expect(response).to have_http_status(:success)
      expect(response.body).to include(this_month_event.title)
      expect(response.body).not_to include(draft_event.title)
    end

    context "with a start/end range" do
      let(:in_range) do
        create(:event, title: "In Range", published: true,
                       start_time: Date.new(2026, 3, 10).in_time_zone + 9.hours,
                       end_time: Date.new(2026, 3, 10).in_time_zone + 11.hours)
      end
      let(:out_of_range) do
        create(:event, title: "Out Of Range", published: true,
                       start_time: Date.new(2026, 5, 10).in_time_zone + 9.hours,
                       end_time: Date.new(2026, 5, 10).in_time_zone + 11.hours)
      end

      it "lists only events within a month range or a single-day range", :aggregate_failures do
        in_range
        out_of_range
        get calendar_path(start: "2026-03-01", end: "2026-03-31")

        expect(response.body).to include(in_range.title)
        expect(response.body).not_to include(out_of_range.title)

        other_march_day = create(:event, title: "Other March Day", published: true,
                                         start_time: Date.new(2026, 3, 20).in_time_zone + 9.hours,
                                         end_time: Date.new(2026, 3, 20).in_time_zone + 11.hours)
        get calendar_path(start: "2026-03-10", end: "2026-03-10")

        expect(response.body).to include(in_range.title)
        expect(response.body).not_to include(out_of_range.title)
        expect(response.body).not_to include(other_march_day.title)
      end
    end

    context "with a type_of filter" do
      let!(:stream) do
        create(:event, title: "Stream One", published: true, type_of: "live_stream",
                       start_time: Time.zone.today.beginning_of_month + 9.hours,
                       end_time: Time.zone.today.beginning_of_month + 11.hours)
      end
      let!(:takeover) do
        create(:event, :takeover, title: "Takeover One", published: true,
                                  start_time: Time.zone.today.beginning_of_month + 9.hours,
                                  end_time: Time.zone.today.beginning_of_month + 11.hours)
      end

      it "lists only events of the requested takeover, meetup, or conference type", :aggregate_failures do
        get calendar_path(type_of: "takeover")
        expect(response.body).to include(takeover.title)
        expect(response.body).not_to include(stream.title)

        meetup = create(:event, title: "Meetup One", published: true, type_of: "meetup",
                                start_time: Time.zone.today.beginning_of_month + 9.hours,
                                end_time: Time.zone.today.beginning_of_month + 11.hours)
        conference = create(:event, title: "Conf One", published: true, type_of: "conference",
                                    start_time: Time.zone.today.beginning_of_month + 12.hours,
                                    end_time: Time.zone.today.beginning_of_month + 14.hours)

        get calendar_path(type_of: "meetup")
        expect(response.body).to include(meetup.title, "calendar__accent--meetup")
        expect(response.body).not_to include(conference.title, stream.title)

        get calendar_path(type_of: "conference")
        expect(response.body).to include(conference.title, "calendar__accent--conference")
        expect(response.body).not_to include(meetup.title, stream.title)
      end
    end

    context "with invalid params" do
      let!(:current) do
        create(:event, title: "Current Month Event", published: true,
                       start_time: Time.zone.today.beginning_of_month + 9.hours,
                       end_time: Time.zone.today.beginning_of_month + 11.hours)
      end

      it "falls back to the current month and ignores a bad type" do
        get calendar_path(start: "not-a-date", end: "garbage", type_of: "bogus")

        expect(response).to have_http_status(:success)
        expect(response.body).to include(current.title)
      end
    end

    context "with calendar widget rendering" do
      it "shows the displayed month name and prev/next links, ignoring a malformed month param",
         :aggregate_failures do
        get calendar_path(start: "2026-03-01", end: "2026-03-31")

        expect(response.body).to include("March 2026")
        expect(response.body).to include("month=2026-02")
        expect(response.body).to include("month=2026-04")

        get calendar_path(start: "2026-03-01", end: "2026-03-31", month: "not-a-month")

        expect(response).to have_http_status(:success)
        expect(response.body).to include("March 2026")
      end

      it "pages the grid to another month without changing the selected range" do
        get calendar_path(start: "2026-03-10", end: "2026-03-12", month: "2026-04")

        # The grid shows the browsed month...
        expect(response.body).to include("April 2026")
        # ...while the selection (date inputs) and nav links keep the chosen range.
        expect(response.body).to include('value="2026-03-10"')
        expect(response.body).to include('value="2026-03-12"')
        expect(response.body).to include("start=2026-03-10")
        expect(response.body).to include("end=2026-03-12")
      end

      it "marks days that have events" do
        create(:event, title: "Dotted Day", published: true,
                       start_time: Date.new(2026, 3, 12).in_time_zone + 9.hours,
                       end_time: Date.new(2026, 3, 12).in_time_zone + 11.hours)
        get calendar_path(start: "2026-03-01", end: "2026-03-31")

        expect(response.body).to include("calendar__day--has-event")
        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>12</)
      end

      it "does not mark days when no events fall in the month" do
        get calendar_path(start: "2025-01-01", end: "2025-01-31")

        expect(response.body).not_to include("calendar__day--has-event")
      end

      it "renders every grid day as a link that keeps the type filter" do
        get calendar_path(start: "2026-03-12", end: "2026-03-12", type_of: "takeover")

        cells = Nokogiri::HTML(response.body).css("[data-calendar-grid] a[data-calendar-day]")
        expect(cells.size).to eq(35)
        march_12 = cells.detect { |cell| cell["data-calendar-day"] == "2026-03-12" }
        expect(march_12["href"]).to eq("/calendar?end=2026-03-12&start=2026-03-12&type_of=takeover")
        expect(march_12["class"]).to eq("calendar__day text-center p-1 calendar__day--selected")
        # March 2026 starts on a Sunday, so the grid ends on Saturday, April 4.
        expect(cells.last["data-calendar-day"]).to eq("2026-04-04")
        expect(cells.last["class"]).to eq("calendar__day text-center p-1 color-base-30")
      end

      it "escapes a type filter that needs URL encoding in the grid links" do
        get calendar_path(start: "2026-03-12", end: "2026-03-12", type_of: "a b&c")

        march_12 = Nokogiri::HTML(response.body).at_css('[data-calendar-day="2026-03-12"]')
        expect(march_12["href"]).to eq("/calendar?end=2026-03-12&start=2026-03-12&type_of=a+b%26c")
      end
    end

    context "with event row details" do
      let!(:row_event) do
        create(:event, title: "Detailed Event", published: true, type_of: "live_stream",
                       start_time: Time.zone.today.beginning_of_month + 9.hours,
                       end_time: Time.zone.today.beginning_of_month + 11.hours)
      end

      it "shows the type label and a view-event link without an attendee count", :aggregate_failures do
        create(:event_signup, event: row_event)
        get calendar_path

        expect(response.body).to include("Live Stream")
        expect(response.body).to include("View event")
        expect(response.body).to include(event_path(row_event.event_name_slug, row_event.event_variation_slug))
        expect(response.body).not_to include("attendee")
      end
    end

    context "with the attending badge" do
      let(:user) { create(:user) }
      let!(:row_event) do
        create(:event, title: "Detailed Event", published: true, type_of: "live_stream",
                       start_time: Time.zone.today.beginning_of_month + 9.hours,
                       end_time: Time.zone.today.beginning_of_month + 11.hours)
      end

      it "shows it only to a signed-in user attending the event", :aggregate_failures do
        get calendar_path
        expect(response.body).to include(row_event.title)
        expect(response.body).not_to include("Attending")

        login_as(user)
        get calendar_path
        expect(response.body).to include(row_event.title)
        expect(response.body).not_to include("Attending")

        create(:event_signup, event: row_event, user: user)
        get calendar_path
        expect(response.body).to include("Attending")
      end
    end

    context "with more events than fit on one page" do
      before do
        stub_const("CalendarController::EVENTS_PER_PAGE", 2)
        month_start = Time.zone.today.beginning_of_month
        3.times do |i|
          create(:event, title: "Paged Event #{i}", published: true,
                         start_time: month_start + 9.hours + i.minutes,
                         end_time: month_start + 11.hours + i.minutes)
        end
      end

      it "shows only the first page with a next-page link, and the remaining events on page two",
         :aggregate_failures do
        get calendar_path
        expect(response.body).to include("Paged Event 0", "Paged Event 1")
        expect(response.body).not_to include("Paged Event 2")
        expect(response.body).to include("page=2")

        get calendar_path(page: 2)
        expect(response.body).to include("Paged Event 2")
        expect(response.body).not_to include("Paged Event 0")
        get calendar_path(page: 3)
        expect(assigns(:events_total_pages)).to eq(2)
      end
    end

    context "with the agenda range header and accent" do
      it "renders a range header and a type accent bar" do
        create(:event, title: "Headered", published: true, type_of: "live_stream",
                       start_time: Date.new(2026, 3, 10).in_time_zone + 9.hours,
                       end_time: Date.new(2026, 3, 10).in_time_zone + 11.hours)
        get calendar_path(start: "2026-03-10", end: "2026-03-12")

        expect(response.body).to include("Mar 10 – 12")
        expect(response.body).to include("calendar__accent--live_stream")
      end
    end

    context "with the dot set spanning the visible month" do
      it "keeps event dots on other days when a single day is selected" do
        create(:event, title: "Day Five", published: true,
                       start_time: Date.new(2026, 3, 5).in_time_zone + 9.hours,
                       end_time: Date.new(2026, 3, 5).in_time_zone + 11.hours)
        create(:event, title: "Day Twenty", published: true,
                       start_time: Date.new(2026, 3, 20).in_time_zone + 9.hours,
                       end_time: Date.new(2026, 3, 20).in_time_zone + 11.hours)

        get calendar_path(start: "2026-03-12", end: "2026-03-12")

        # Dots come from the whole month, not just the selected day.
        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>5</)
        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>20</)
      end
    end

    context "with a multi-day event" do
      let!(:multi_day) do
        create(:event, title: "Nine Day Conference", published: true,
                       start_time: Date.new(2026, 3, 10).in_time_zone + 9.hours,
                       end_time: Date.new(2026, 3, 18).in_time_zone + 17.hours)
      end

      let!(:overlapping_event) do
        create(:event, title: "Overlapping Conference", published: true,
                       start_time: Date.new(2026, 3, 14).in_time_zone + 9.hours,
                       end_time: Date.new(2026, 3, 20).in_time_zone + 17.hours)
      end

      it "dots every spanned day once, and lists the event with its full range on any day it spans",
         :aggregate_failures do
        get calendar_path(start: "2026-03-01", end: "2026-03-31")

        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>10</)
        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>14</)
        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>18</)
        march_14_cell = Nokogiri::HTML(response.body).css('[data-calendar-day="2026-03-14"]')
        expect(march_14_cell.size).to eq(1)
        expect(march_14_cell.first["class"]).to include("calendar__day--has-event")

        get calendar_path(start: "2026-03-14", end: "2026-03-14")
        expect(response.body).to include(multi_day.title, overlapping_event.title)

        get calendar_path(start: "2026-03-10", end: "2026-03-10")
        expect(response.body).to include(multi_day.title)
        expect(response.body).to include("10 Mar 09:00")
        expect(response.body).to include("18 Mar 17:00")
      end
    end

    context "with a very long duration event" do
      let!(:long_event) do
        create(:event, title: "Year Long Event", published: true,
                       start_time: Date.new(2026, 1, 1).in_time_zone,
                       end_time: Date.new(2027, 1, 1).in_time_zone)
      end

      it "is clamped to the grid month and dots the visible days safely" do
        get calendar_path(start: "2026-03-01", end: "2026-03-31")

        expect(response.body).to include(long_event.title)
        # Ensure it dots days in March 2026 safely
        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>15</)
      end
    end

    context "with the date-range picker" do
      it "renders start and end date inputs prefilled with the range" do
        get calendar_path(start: "2026-03-10", end: "2026-03-12")

        expect(response.body).to include('name="start"')
        expect(response.body).to include('name="end"')
        expect(response.body).to include('value="2026-03-10"')
        expect(response.body).to include('value="2026-03-12"')
      end
    end

    context "with query efficiency" do
      it "skips the agenda and signup queries when no event days fall in the in-grid range" do
        login_as(create(:user))
        queries = []
        callback = lambda { |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        }

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get calendar_path(start: "2025-01-15", end: "2025-01-15")
        end

        event_queries = queries.grep(/FROM "events"/)
        expect(event_queries.size).to eq(1)
        expect(queries.grep(/FROM "event_signups"/)).to be_empty
      end

      it "skips an empty off-grid agenda while keeping the displayed month's dots", :aggregate_failures do
        create(:event, :takeover, published: true, start_time: Time.zone.local(2026, 4, 10, 9),
                                  end_time: Time.zone.local(2026, 4, 10, 11))
        create(:event, published: true, type_of: "meetup", start_time: Time.zone.local(2026, 3, 10, 9),
                       end_time: Time.zone.local(2026, 3, 10, 11))
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "events"') }

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get calendar_path(start: "2026-03-10", month: "2026-04", type_of: "takeover")
        end

        expect(response.body).to include(I18n.t("views.calendar.empty"))
        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>10</)
        expect(queries.size).to eq(1)
        expect(queries.first).not_to include('"events"."title"')
      end

      it "still queries the agenda when the selected range is outside the displayed month grid" do
        march_event = create(:event, title: "March Event Viewed From April", published: true,
                                     start_time: Date.new(2026, 3, 10).in_time_zone + 9.hours,
                                     end_time: Date.new(2026, 3, 10).in_time_zone + 11.hours)

        get calendar_path(start: "2026-03-10", end: "2026-03-12", month: "2026-04")

        expect(response.body).to include(march_event.title)
      end

      it "paginates the full off-grid agenda when a multi-day event also spans the grid", :aggregate_failures do
        stub_const("CalendarController::EVENTS_PER_PAGE", 1)
        first = create(:event, title: "Spanning Event", start_time: Time.zone.local(2026, 3, 10),
                               end_time: Time.zone.local(2026, 4, 2))
        second = create(:event, title: "Second Event", start_time: Time.zone.local(2026, 3, 10, 12),
                                end_time: Time.zone.local(2026, 3, 10, 14))

        get calendar_path(start: "2026-03-10", month: "2026-04", page: 2)

        expect(response.body).to include(second.title, "calendar__page-btn--current")
        expect(response.body).not_to include(first.title)
        expect(response.body).to match(/calendar__day--has-event[^"]*"[^>]*>2</)
      end

      it "selects only agenda columns without hydrating body_markdown or processed_html" do
        create(:event, title: "Agenda Column Event", published: true,
                       start_time: Time.zone.today.beginning_of_month + 9.hours,
                       end_time: Time.zone.today.beginning_of_month + 11.hours)
        queries = []
        callback = lambda { |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        }

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get calendar_path
        end

        agenda_query = queries.grep(/FROM "events".*ORDER BY/m).first
        expect(agenda_query).to be_present
        expect(agenda_query).not_to include('"events".*')
        expect(agenda_query).not_to include("body_markdown")
        expect(agenda_query).not_to include("processed_html")
      end

      it "links delegated events to their page without hydrating page bodies" do
        page = create(:page, slug: "calendar-delegated-page", is_top_level_path: true)
        create(:event, title: "Delegated Event", published: true, delegate_to_page: true, page: page,
                       start_time: Time.zone.today.beginning_of_month + 9.hours,
                       end_time: Time.zone.today.beginning_of_month + 11.hours)
        queries = []
        callback = lambda { |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        }

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get calendar_path
        end

        expect(response.body).to include('href="/calendar-delegated-page"')
        page_queries = queries.grep(/FROM "pages"/)
        expect(page_queries.size).to eq(1)
        expect(page_queries.first).not_to include('"pages".*')
        expect(page_queries.first).not_to include("body_markdown")
      end

      it "skips the pagination COUNT(*) query when the selected range fits within the displayed grid",
         :aggregate_failures do
        stub_const("CalendarController::EVENTS_PER_PAGE", 2)
        month_start = Time.zone.today.beginning_of_month
        3.times do |i|
          create(:event, title: "Grid Paged Event #{i}", published: true,
                         start_time: month_start + 9.hours + i.minutes,
                         end_time: month_start + 11.hours + i.minutes)
        end

        queries = []
        callback = lambda { |_name, _start, _finish, _id, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA"
        }

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get calendar_path
        end

        expect(response.body).to include("page=2")
        expect(queries.grep(/SELECT COUNT\(\*\).*FROM "events"/i)).to be_empty
      end

      it "caches published event time spans in Rails.cache and resists stale fills", :aggregate_failures do
        allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
        params = { start: "2025-02-15", end: "2025-02-15", month: "2025-03", type_of: "takeover" }
        get calendar_path(start: "2025-01-15", end: "2025-01-15")
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('FROM "events"') }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get calendar_path(params) }
        expect(response).to have_http_status(:success)
        expect(queries).to be_empty

        t = Time.zone.local(2025, 2, 15, 9)
        event = create(:event, :takeover, title: "Fresh Event", published: true, start_time: t, end_time: t + 2.hours)
        get calendar_path(params)
        expect(response.body).to include(event.title)

        event.update!(published: false)
        republished = false
        allow(Event).to receive(:fetch_published_time_spans).and_wrap_original do |orig|
          stale = orig.call
          republished ||= event.update!(published: true)
          stale
        end
        expect(Event.published_time_spans).to be_empty
        get calendar_path(params)
        expect(response.body).to include(event.title)
        event.destroy!
        expect(Event.published_time_spans).to be_empty
      end
    end

    context "with out-of-range year parameters" do
      it "falls back to the current month when start, end, or month years are outside VALID_YEAR_RANGE",
         :aggregate_failures do
        current_month_label = Time.zone.today.strftime("%B %Y")

        get calendar_path(start: "0973-11-11", end: "0973-11-11", month: "0973-11")
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(current_month_label)
        expect(response.body).not_to include("0973-11-11")

        get calendar_path(start: "1405-02-19", end: "1405-02-19")
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(current_month_label)
      end
    end
  end
end
