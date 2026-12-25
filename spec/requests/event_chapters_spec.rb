require "rails_helper"

RSpec.describe "Event chapters and timestamp seeking" do
  let(:talk) do
    create(
      :event,
      type_of: :live_stream,
      title: "Scaling SQLite in Production",
      primary_stream_url: "https://www.youtube.com/embed/M7lc1UVf-VE",
      start_time: 2.days.ago,
      end_time: 2.days.ago + 45.minutes,
      data: {
        "chapters" => [
          { "seconds" => 0, "title" => "Introduction", "summary" => "Why SQLite works for read-heavy workloads." },
          { "seconds" => 125, "title" => "WAL Mode & Indexing", "summary" => "Tuning FTS5 and concurrent reads." },
        ]
      },
    )
  end

  it "appends enablejsapi=1 to YouTube embed URLs and renders accessible chapter links" do
    expect(talk.stream_embed_url).to include("enablejsapi=1")
    expect(talk.stream_embed_url.scan("enablejsapi=").size).to eq(1)

    get talk.path

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    rows = doc.css(".event-chapters a.event-chapter-row")
    expect(rows.size).to eq(2)
    expect(rows.first["href"]).to eq("https://www.youtube.com/watch?v=M7lc1UVf-VE&t=0s")
    expect(rows.first["aria-label"]).to eq("Jump to 00:00: Introduction")
    expect(rows.last["href"]).to eq("https://www.youtube.com/watch?v=M7lc1UVf-VE&t=125s")
    expect(rows.last.text).to include("02:05", "WAL Mode & Indexing", "Tuning FTS5 and concurrent reads.")
  end

  it "omits the chapters section when an event has no chapters" do
    plain = create(
      :event,
      type_of: :live_stream,
      primary_stream_url: "https://www.youtube.com/embed/M7lc1UVf-VE",
      data: {},
    )

    get plain.path

    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css(".event-chapters")).to be_nil
  end

  it "skips malformed or out-of-bounds chapters and escapes chapter text" do
    mixed = create(
      :event,
      type_of: :live_stream,
      primary_stream_url: "https://www.youtube.com/embed/M7lc1UVf-VE",
      data: {
        "chapters" => [
          "not-a-hash",
          { "seconds" => -5, "title" => "Negative" },
          { "seconds" => "abc", "title" => "Non-numeric" },
          { "seconds" => 999_999, "title" => "Out of bounds" },
          { "seconds" => 10, "title" => "   " },
          { "seconds" => 42, "title" => "<b>Safe</b>", "summary" => "<script>alert(1)</script>" },
        ]
      },
    )

    get mixed.path

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    rows = doc.css(".event-chapters a.event-chapter-row")
    expect(rows.size).to eq(1)
    expect(rows.first["href"]).to eq("https://www.youtube.com/watch?v=M7lc1UVf-VE&t=42s")
    expect(rows.first.at_css(".event-chapter-row__title").text).to eq("<b>Safe</b>")
    expect(rows.first.at_css(".event-chapter-row__summary").text).to eq("<script>alert(1)</script>")
    expect(response.body).not_to include("<script>alert(1)</script>")
  end

  it "omits the chapters section when all chapter entries are invalid" do
    invalid_only = create(
      :event,
      type_of: :live_stream,
      primary_stream_url: "https://www.youtube.com/embed/M7lc1UVf-VE",
      data: { "chapters" => [{ "seconds" => -1, "title" => "Bad" }, "junk"] },
    )

    get invalid_only.path

    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css(".event-chapters")).to be_nil
  end

  it "renders non-interactive chapter text when the stream is not YouTube" do
    twitch_talk = create(
      :event,
      type_of: :live_stream,
      primary_stream_url: "https://player.twitch.tv/?channel=devcommunity&parent=dev.to",
      data: { "chapters" => [{ "seconds" => 60, "title" => "Kickoff" }] },
    )

    get twitch_talk.path

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    expect(doc.css(".event-chapters a.event-chapter-row")).to be_empty
    expect(doc.css(".event-chapters div.event-chapter-row").text).to include("01:00", "Kickoff")
  end

  it "formats multi-hour timestamps as H:MM:SS and renders chapters on gathering pages", :aggregate_failures do
    conf = create(
      :event,
      type_of: :conference,
      primary_stream_url: "https://www.youtube.com/embed/M7lc1UVf-VE",
      data: { "chapters" => [{ "seconds" => 7265, "title" => "Closing Keynote" }] },
    )

    get conf.path

    expect(response).to have_http_status(:ok)
    doc = Nokogiri::HTML(response.body)
    row = doc.at_css(".event-body-card .event-chapters a.event-chapter-row")
    expect(row).to be_present
    expect(row.text).to include("2:01:05", "Closing Keynote")
    expect(row["aria-label"]).to eq("Jump to 2:01:05: Closing Keynote")
    expect(doc.at_css("#event-chapters-status-#{conf.id}")).to be_present
  end

  it "still renders the screen-reader seek status region when an event has no chapters" do
    plain = create(
      :event,
      type_of: :live_stream,
      primary_stream_url: "https://www.youtube.com/embed/M7lc1UVf-VE",
      data: {},
    )

    get plain.path

    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css("#event-chapters-status-#{plain.id}")).to be_present
  end

  it "preserves stored chapters when an admin updates other event fields via Admin UI", :aggregate_failures do
    admin = create(:user, :super_admin)
    sign_in admin

    patch admin_event_path(talk), params: {
      event: {
        title: "Scaling SQLite in Production (Edited)",
        data: { location: "Remote" }
      }
    }

    expect(response).to have_http_status(:found)
    talk.reload
    expect(talk.title).to eq("Scaling SQLite in Production (Edited)")
    expect(talk.data["location"]).to eq("Remote")
    expect(talk.data["chapters"]).to eq([
                                          { "seconds" => 0, "title" => "Introduction",
                                            "summary" => "Why SQLite works for read-heavy workloads." },
                                          { "seconds" => 125, "title" => "WAL Mode & Indexing",
                                            "summary" => "Tuning FTS5 and concurrent reads." },
                                        ])
  end
end
