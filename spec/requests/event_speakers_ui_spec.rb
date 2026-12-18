require "rails_helper"

RSpec.describe "Event speaker attribution" do
  let(:speaker) { create(:user) }
  let(:talk) { create(:event, title: "Ruby internals") }
  let(:conference) { create(:event, type_of: :conference, title: "Ruby Summit") }

  it "links the speaker preview, keeps unlinked names in order and leaves the host intact" do
    host = create(:user)
    talk.update!(user: host)
    create(:event_speaker, event: talk, user: speaker, display_name: "Ruby Expert", position: 1)
    create(:event_speaker, event: talk, display_name: "Guest")

    get talk.path

    cards = Nokogiri::HTML(response.body).css("#event-speakers > ul > li")
    expect(cards.first.text.strip).to eq("Guest")
    expect(cards.first.css("a")).to be_empty
    link = cards.last.at_css("a.profile-preview-card__trigger")
    expect(link["href"]).to eq(speaker.path)
    expect(link.text).to include("Ruby Expert", "@#{speaker.username}")
    expect(link.at_css("img.crayons-avatar__image")).to be_present
    expect(cards.last.at_css(".profile-preview-card__content")).to be_present
    expect(response.body).not_to include(speaker.email)
    expect(talk.reload.user_id).to eq(host.id)
  end

  it "counts each member's published sessions once and excludes unlinked and draft speakers" do
    other = create(:user)
    second = create(:event)
    draft = create(:event, :unpublished)
    [talk, second, draft].each do |event|
      create(:event_membership, parent_event: conference, child_event: event)
      create(:event_speaker, event: event, user: speaker)
    end
    create(:event_speaker, event: draft, user: create(:user))
    create(:event_speaker, event: second, user: other)
    create(:event_speaker, event: talk, display_name: "Guest")

    get conference.path

    roster = Nokogiri::HTML(response.body).at_css("#event-speaker-roster")
    expect(roster.text).to include("#{Settings::Community.community_name} speakers at this event")
    expect(roster.css(".profile-preview-card__trigger").pluck("href")).to eq([speaker.path, other.path])
    expect(roster.css(".events-count").map(&:text)).to eq(["2 talks", "1 talk"])
    expect(roster.css(".profile-preview-card__content").size).to eq(2)
    expect(roster.text).not_to include("Guest")
  end

  it "loads preview data in batches even when a non-conference parent has several speakers" do
    parent = create(:event)
    create(:event_membership, parent_event: parent, child_event: talk)
    create(:event_speaker, event: talk, user: speaker)
    single_count = speaker_query_count(parent)

    create_list(:user, 3).each { |user| create(:event_speaker, event: talk, user: user) }
    expect(speaker_query_count(parent)).to be <= single_count
    expect(Nokogiri::HTML(response.body).css("#event-speaker-roster .profile-preview-card").size).to eq(4)
  end

  def speaker_query_count(parent)
    queries = []
    capture = lambda do |*, payload|
      queries << payload[:sql] if payload[:sql].match?(/FROM "(?:users|profiles|users_settings|roles|event_speakers)"/)
    end
    ActiveSupport::Notifications.subscribed(capture, "sql.active_record") { get parent.path }

    queries.size
  end

  it "shows only the ten newest published linked talks and public conference titles" do
    create(:event_membership, parent_event: conference, child_event: talk)
    create(:event_speaker, event: talk, user: speaker)
    create(:event_speaker, event: create(:event, :unpublished), user: speaker)
    create(:event_speaker, event: create(:event), user: create(:user))
    older = Array.new(10) do |index|
      event = create(:event, start_time: (index + 1).days.ago)
      create(:event_speaker, event: event, user: speaker)
      event
    end
    hidden = create(:event, :unpublished, type_of: :conference, title: "Private Summit")
    create(:event_membership, parent_event: hidden, child_event: older.first)

    get speaker.path

    card = Nokogiri::HTML(response.body).at_css("section[aria-labelledby='conference-talks']")
    expect(card.text).to include("Conference Talks", talk.title, conference.title)
    expect(card.text).not_to include(hidden.title)
    expect(card.css("a").pluck("href")).to eq([talk, *older.first(9)].map(&:path))
  end

  it "omits the profile card when the only linked talk is a draft" do
    create(:event_speaker, event: create(:event, :unpublished), user: speaker)

    get speaker.path

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Conference Talks")
  end
end
