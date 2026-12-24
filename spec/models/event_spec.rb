require "rails_helper"

RSpec.describe Event do
  describe "semantic embedding" do
    it "ranks events by cosine distance" do
      create(:event, semantic_embedding: Array.new(768, -0.25))
      closest = create(:event, semantic_embedding: Array.new(768, 0.25))

      neighbors = described_class.nearest_neighbors(:semantic_embedding, Array.new(768, 0.5), distance: "cosine")
      expect(neighbors.first).to eq(closest)
    end

    [Float::NAN, Float::INFINITY, 1e100].each do |value|
      it "rejects #{value} as a vector component" do
        event = build(:event, semantic_embedding: Array.new(768, value))

        expect(event).not_to be_valid
        expect(event.errors[:semantic_embedding]).to be_present
      end
    end
  end

  describe "challenge schedule delivery" do
    let(:challenge) { create(:event, type_of: :challenge) }
    let(:worker) { Trackable::DispatchWorker }

    before do
      FeatureFlag.enable(:challenge_schedule_cdp_push)
      allow(Trackable::Registry).to receive(:active_names).and_return(%i[null customerio_cdp])
    end

    %i[start_time end_time].each do |attribute|
      it "enqueues a CDP snapshot when #{attribute} changes after commit" do
        version = "2026-12-18T14:01:02.345678Z"
        changed_time = (challenge.public_send(attribute) + 1.hour).getlocal("-05:00")

        expect do
          challenge.update!(attribute => changed_time, :updated_at => Time.iso8601(version))
        end.to change { worker.jobs.size }.by(1)

        properties = {
          "challenge_id" => challenge.id,
          "start_time" => challenge.start_time.utc.iso8601(6),
          "end_time" => challenge.end_time.utc.iso8601(6),
          "schedule_version" => version
        }
        expect(worker.jobs.last["args"]).to eq(
          ["customerio_cdp", "challenge_schedule_updated", [], properties, version],
        )
      end
    end

    it "sends the current schedule when an existing draft challenge is published" do
      draft = create(:event, :unpublished, type_of: :challenge)
      draft_end_time = draft.end_time + 1.day
      expect { draft.update!(end_time: draft_end_time) }.not_to change { worker.jobs.size }

      expect { draft.update!(published: true) }.to change { worker.jobs.size }.by(1)
      expect(worker.jobs.last["args"][3]["end_time"]).to eq(draft_end_time.utc.iso8601(6))
    end

    it "sends a zero-duration schedule when the challenge end equals its start" do
      expect { challenge.update!(end_time: challenge.start_time) }.to change { worker.jobs.size }.by(1)

      time = challenge.reload.start_time.utc.iso8601(6)
      expect(worker.jobs.last["args"][3]).to include("start_time" => time, "end_time" => time)
    end

    it "does not send when an update is rolled back by the outer transaction" do
      challenge

      expect do
        described_class.transaction(requires_new: true) do
          described_class.transaction(requires_new: true) do
            challenge.update!(end_time: challenge.end_time + 1.day)
          end
          raise ActiveRecord::Rollback
        end
      end.not_to change { worker.jobs.size }
    end

    it "sends the committed schedule even when another save follows the edit in the same transaction" do
      end_time = challenge.end_time + 1.day

      expect do
        described_class.transaction(requires_new: true) do
          challenge.update!(end_time: end_time)
          challenge.update!(title: "Renamed challenge")
        end
      end.to change { worker.jobs.size }.by(1)
      expect(worker.jobs.last["args"][3]).to include(
        "end_time" => end_time.utc.iso8601(6),
        "schedule_version" => challenge.reload.updated_at.utc.iso8601(6),
      )
    end

    it "does not send a schedule for a challenge unpublished in the same transaction" do
      challenge

      expect do
        described_class.transaction(requires_new: true) do
          challenge.update!(end_time: challenge.end_time + 1.day)
          challenge.update!(published: false)
        end
      end.not_to change { worker.jobs.size }
    end

    it "does not send on unrelated changes to a published challenge" do
      expect { challenge.update!(title: "Renamed challenge") }.not_to change { worker.jobs.size }
    end

    it "does not send schedule changes for a different event type" do
      event = create(:event, type_of: :meetup)
      expect { event.update!(end_time: event.end_time + 1.day) }.not_to change { worker.jobs.size }
    end

    it "does not enqueue until the rollout flag is enabled" do
      FeatureFlag.disable(:challenge_schedule_cdp_push)

      expect { challenge.update!(end_time: challenge.end_time + 1.day) }.not_to change { worker.jobs.size }
    end

    it "does not enqueue when the CDP adapter is inactive" do
      allow(Trackable::Registry).to receive(:active_names).and_return([:null])

      expect { challenge.update!(end_time: challenge.end_time + 1.day) }.not_to change { worker.jobs.size }
    end

    it "reports a failed enqueue without failing the committed edit" do
      error = Redis::CannotConnectError.new("Redis unavailable")
      allow(worker).to receive(:perform_async).and_raise(error)
      allow(Rails.error).to receive(:report)

      end_time = challenge.end_time + 1.day
      challenge.update!(end_time: end_time)

      expect(challenge.reload.end_time).to eq(end_time)
      expect(Rails.error).to have_received(:report).with(
        error, context: { challenge_id: challenge.id, event: "challenge_schedule_updated" }
      )
    end
  end

  describe "associations" do
    it { is_expected.to belong_to(:user).optional }
    it { is_expected.to belong_to(:organization).optional }
    it { is_expected.to belong_to(:page).optional }
    it { is_expected.to have_many(:emails).dependent(:nullify) }
    it { is_expected.to have_many(:articles).dependent(:nullify) }
  end

  describe "enums" do
    it do
      expect(subject).to define_enum_for(:type_of).with_values(
        live_stream: 0,
        takeover: 1,
        other: 2,
        challenge: 3,
        meetup: 4,
        conference: 5,
      )
    end

    it do
      expect(subject).to define_enum_for(:broadcast_config).with_values(
        no_broadcast: 0,
        tagged_broadcast: 1,
        global_broadcast: 2,
      )
    end
  end

  describe "validations" do
    let(:subject) { build(:event, event_name_slug: "test-event", event_variation_slug: "v1") }

    it { is_expected.to validate_presence_of(:title) }
    it { is_expected.to validate_presence_of(:start_time) }
    it { is_expected.to validate_presence_of(:end_time) }
    it { is_expected.to validate_presence_of(:event_name_slug) }
    it { is_expected.to validate_presence_of(:event_variation_slug) }

    it "requires uniqueness of event_variation_slug scoped to event_name_slug" do
      create(:event, event_name_slug: "test-event", event_variation_slug: "v1")
      duplicate = build(:event, event_name_slug: "test-event", event_variation_slug: "v1")
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:event_variation_slug]).to include("has already been taken")

      different = build(:event, event_name_slug: "test-event-2", event_variation_slug: "v1")
      expect(different).to be_valid
    end

    describe "slug formats" do
      it "allows valid slugs" do
        expect(build(:event, event_name_slug: "valid-1", event_variation_slug: "valid-2")).to be_valid
      end

      it "rejects invalid slugs" do
        bad_event = build(:event, event_name_slug: "Invalid_1", event_variation_slug: "V 2!")
        expect(bad_event).not_to be_valid
        expect(bad_event.errors[:event_name_slug]).to be_present
        expect(bad_event.errors[:event_variation_slug]).to be_present
      end
    end

    describe "primary_stream_url format" do
      it "allows valid youtube, twitch, or streamyard https URLs" do
        expect(build(:event, primary_stream_url: "https://www.youtube.com/watch?v=1234567890a")).to be_valid
        expect(build(:event, primary_stream_url: "https://twitch.tv/ThePracticalDev")).to be_valid
        expect(build(:event, primary_stream_url: "https://streamyard.com/watch/12345")).to be_valid
      end

      it "rejects non-https, XSS, or unknown URLs" do
        expect(build(:event, primary_stream_url: "http://twitch.tv/test")).not_to be_valid
        expect(build(:event, primary_stream_url: "https://example.com")).not_to be_valid
        expect(build(:event, primary_stream_url: "javascript:alert(1)")).not_to be_valid
      end
    end

    describe "page delegation validation" do
      it "requires page when delegate_to_page is true" do
        event = build(:event, delegate_to_page: true, page: nil)
        expect(event).not_to be_valid
        expect(event.errors[:page]).to include("can't be blank")

        page = build(:page)
        event.page = page
        expect(event).to be_valid
      end

      it "does not require page when delegate_to_page is false" do
        event = build(:event, delegate_to_page: false, page: nil)
        expect(event).to be_valid
      end
    end
  end

  describe "#format_stream_urls" do
    it "automatically binds chat_url and embedded URLs for Twitch" do
      event = create(:event, primary_stream_url: "https://twitch.tv/ThePracticalDev")
      expect(event.primary_stream_url).to include("player.twitch.tv/?channel=ThePracticalDev")
      expect(event.data["chat_url"]).to include("twitch.tv/embed/ThePracticalDev/chat")
    end

    it "automatically binds chat_url and embedded URLs for YouTube" do
      event = create(:event, primary_stream_url: "https://youtu.be/abcdefghijk")
      expect(event.primary_stream_url).to include("youtube.com/embed/abcdefghijk?autoplay=1")
      expect(event.data["chat_url"]).to include("youtube.com/live_chat?v=abcdefghijk")
    end

    it "automatically embeds URLs for Streamyard and does not set chat_url" do
      event1 = create(:event, primary_stream_url: "https://streamyard.com/watch/12345")
      expect(event1.primary_stream_url).to eq("https://streamyard.com/e/12345")
      expect(event1.data["chat_url"]).to be_nil

      event2 = create(:event, primary_stream_url: "https://streamyard.com/e/12345")
      expect(event2.primary_stream_url).to eq("https://streamyard.com/e/12345")

      event3 = create(:event, primary_stream_url: "https://streamyard.com/12345")
      expect(event3.primary_stream_url).to eq("https://streamyard.com/e/12345")
    end
  end

  describe "#ensure_broadcast_billboards_and_workers" do
    it "does not generate billboards for no_broadcast events" do
      event = create(:event, broadcast_config: "no_broadcast")
      expect(event.billboards).to be_empty
    end

    it "generates fully formulated HTML billboards containing dynamic parameters for a takeover" do
      user = create(:user)
      event = create(:event,
                     broadcast_config: "global_broadcast",
                     type_of: "takeover",
                     title: "Test HTML Event",
                     description: "A very exciting summary",
                     event_name_slug: "test-html-event",
                     event_variation_slug: "v1",
                     data: { "image_url" => "https://dummyimage.com/img.jpg" },
                     user: user)

      # 2 billboards (feed_first, post_fixed_bottom)
      expect(event.billboards.count).to eq(2)

      feed_bb = event.billboards.find_by(placement_area: "feed_first")
      post_bb = event.billboards.find_by(placement_area: "post_fixed_bottom")

      expect(feed_bb.published).to be(true)
      expect(feed_bb.approved).to be(false) # Needs worker to approve

      expect(feed_bb.render_mode).to eq("raw")
      expect(feed_bb.template).to eq("authorship_box")
      expect(post_bb.template).to eq("authorship_box")
      expect(feed_bb.custom_display_label).to eq("#{Settings::Community.community_name} Takeovers")

      expect(feed_bb.name).to start_with("takeover_")
      expect(feed_bb.dismissal_sku).to start_with("takeover_")
      expect(feed_bb.name).to include("_feed")

      expect(post_bb.render_mode).to eq("raw")
      expect(post_bb.template).to eq("authorship_box")
      expect(post_bb.dismissal_sku).to eq(feed_bb.dismissal_sku)
      expect(post_bb.name).to include("_post")
      expect(post_bb.name).not_to eq(feed_bb.name)

      # Assert the HTML was injected cleanly inside body_markdown using user fallback
      expect(feed_bb.body_markdown).to include("id=\"event-takeover-image-feed\"")
      expect(feed_bb.body_markdown).to include("Tune in to the full event")
      expect(feed_bb.body_markdown).to include("Test HTML Event")
      expect(feed_bb.body_markdown).to include("A very exciting summary")
      expect(feed_bb.body_markdown).to include("/events/test-html-event/v1")
      expect(feed_bb.body_markdown).to include("https://dummyimage.com/img.jpg")

      expect(post_bb.body_markdown).to include("id=\"event-takeover-image\"")
    end

    it "generates persistent on-post billboard with minimized HTML for a live_stream event" do
      user = create(:user)
      event = create(:event,
                     broadcast_config: "global_broadcast",
                     type_of: "live_stream",
                     title: "Test Live Stream Event",
                     description: "A live broadcast summary",
                     event_name_slug: "test-live-stream",
                     event_variation_slug: "v1",
                     user: user)

      expect(event.billboards.count).to eq(2)

      feed_bb = event.billboards.find_by(placement_area: "feed_first")
      post_bb = event.billboards.find_by(placement_area: "post_fixed_bottom")

      expect(feed_bb.custom_display_label).to eq("#{Settings::Community.community_name} Live Events")

      expect(post_bb.special_behavior).to eq("persistent")
      expect(post_bb.minimized_body_markdown).to include("live-stream-minimized")
      expect(post_bb.minimized_body_markdown).to include("Test Live Stream Event")
      expect(post_bb.minimized_body_markdown).to include("A live broadcast summary")
      expect(post_bb.minimized_body_markdown).to include("/events/test-live-stream/v1")
      expect(post_bb.minimized_body_markdown).to include("media-wrapper-minimized")
      expect(post_bb.minimized_body_markdown).to include("player-container-minimized")
      expect(post_bb.minimized_processed_html).to include("live-stream-minimized")
    end
  end

  describe "Callbacks" do
    it "registers #bust_upcoming_events_cache as an after_commit callback" do
      callback_names = described_class._commit_callbacks.select { |cb| cb.kind == :after }.map(&:filter)
      expect(callback_names).to include(:bust_upcoming_events_cache)
    end
  end

  describe "priority_elevation and elevated flag synchronization" do
    it "automatically enables elevated when priority_elevation is set to true", :aggregate_failures do
      event = create(:event, elevated: false, priority_elevation: true)

      expect(event.priority_elevation).to be(true)
      expect(event.elevated).to be(true)
      expect(described_class.priority_elevated).to include(event)
      expect(described_class.elevated).to include(event)
    end

    it "clears priority_elevation when elevated is explicitly disabled", :aggregate_failures do
      event = create(:event, elevated: true, priority_elevation: true)

      event.update!(elevated: false)

      expect(event.reload.elevated).to be(false)
      expect(event.priority_elevation).to be(false)
    end

    it "keeps elevated true when only priority_elevation is disabled", :aggregate_failures do
      event = create(:event, elevated: true, priority_elevation: true)

      event.update!(priority_elevation: false)

      expect(event.reload.elevated).to be(true)
      expect(event.priority_elevation).to be(false)
    end
  end

  describe "#bust_upcoming_events_cache" do
    let(:memory_store) { ActiveSupport::Cache.lookup_store(:memory_store) }

    before do
      allow(Rails).to receive(:cache).and_return(memory_store)
      Rails.cache.clear
    end

    after do
      Rails.cache.clear
    end

    it "deletes the upcoming_elevated_events cache key" do
      Rails.cache.write("upcoming_elevated_events", ["cached_data"])
      expect(Rails.cache.read("upcoming_elevated_events")).to eq(["cached_data"])

      build(:event).send(:bust_upcoming_events_cache)

      expect(Rails.cache.read("upcoming_elevated_events")).to be_nil
    end
  end

  describe "bg_color_hex validation" do
    it "validates format of bg_color_hex when present" do
      valid_event = build(:event, bg_color_hex: "#3B49DF")
      invalid_event = build(:event, bg_color_hex: "invalid-hex")
      short_event = build(:event, bg_color_hex: "#123")

      expect(valid_event).to be_valid
      expect(invalid_event).not_to be_valid
      expect(short_event).not_to be_valid
    end
  end

  describe "#set_default_bg_color_hex" do
    it "preserves explicitly assigned bg_color_hex" do
      supported_tag = create(:tag, name: "ruby", supported: true, bg_color_hex: "#CC342D")
      event = create(:event, bg_color_hex: "#7C3AED")
      event.tags << supported_tag
      event.save!

      expect(event.reload.bg_color_hex).to eq("#7C3AED")
    end

    it "auto-populates bg_color_hex from the first supported tag on save when blank" do
      supported_tag = create(:tag, name: "ruby", supported: true, bg_color_hex: "#CC342D")
      event = build(:event, bg_color_hex: nil)
      event.tags << supported_tag
      event.save!

      expect(event.reload.bg_color_hex).to eq("#CC342D")
    end

    it "leaves bg_color_hex nil when tags are unsupported or without color" do
      unsupported_tag = create(:tag, name: "customtag", supported: false, bg_color_hex: "#112233")
      event = build(:event, bg_color_hex: nil)
      event.tags << unsupported_tag
      event.save!

      expect(event.reload.bg_color_hex).to be_nil
    end
  end

  describe "#background_hex_color" do
    it "returns the stored bg_color_hex if present" do
      event = build(:event, bg_color_hex: "#DB2777")
      expect(event.background_hex_color).to eq("#DB2777")
    end

    it "deterministically chooses from DEFAULT_HEX_COLORS when bg_color_hex is nil" do
      event = build(:event, id: 1, bg_color_hex: nil)
      expected_color = Event::DEFAULT_HEX_COLORS[1 % Event::DEFAULT_HEX_COLORS.size]
      expect(event.background_hex_color).to eq(expected_color)
    end
  end

  describe "#gradient_background_css" do
    it "returns a linear gradient string with shaded tones" do
      event = build(:event, id: 2, bg_color_hex: "#0D9488")
      css = event.gradient_background_css
      expect(css).to start_with("linear-gradient(135deg,")
      expect(css).to include("#0D9488")
    end
  end

  describe "#social_image_url" do
    it "returns the fallback main social image when cover_image is blank" do
      event = build(:event, cover_image: nil)
      expect(event.social_image_url).to eq(Settings::General.main_social_image.to_s)
    end

    it "returns the cover image url when cover_image is present" do
      event = create(:event, cover_image: Rack::Test::UploadedFile.new(
        Rails.root.join("spec/fixtures/files/800x600.png"),
        "image/png",
      ))
      expect(event.social_image_url).to be_present
      expect(event.social_image_url).to include("800x600.png").or include("uploads/events/cover_image")
    end
  end

  describe "#live?" do
    it "returns true when current time is between start_time and end_time" do
      event = build(:event, start_time: 1.hour.ago, end_time: 1.hour.from_now)
      expect(event.live?).to be(true)
    end

    it "returns false when start_time is in the future" do
      event = build(:event, start_time: 1.hour.from_now, end_time: 2.hours.from_now)
      expect(event.live?).to be(false)
    end

    it "returns false when end_time is in the past" do
      event = build(:event, start_time: 2.hours.ago, end_time: 1.hour.ago)
      expect(event.live?).to be(false)
    end
  end

  describe "#formatted_date_range" do
    it "formats same-month date ranges as 'MMM D - D'" do
      event = build(
        :event,
        start_time: Time.zone.local(2026, 8, 28, 10, 0),
        end_time: Time.zone.local(2026, 8, 30, 18, 0),
      )
      expect(event.formatted_date_range).to eq("AUG 28 - 30")
    end

    it "formats cross-month date ranges as 'MMM D - MMM D'" do
      event = build(
        :event,
        start_time: Time.zone.local(2026, 8, 30, 10, 0),
        end_time: Time.zone.local(2026, 9, 2, 18, 0),
      )
      expect(event.formatted_date_range).to eq("AUG 30 - SEP 2")
    end

    it "formats single-day events as 'MMM D'" do
      event = build(
        :event,
        start_time: Time.zone.local(2026, 8, 28, 10, 0),
        end_time: Time.zone.local(2026, 8, 28, 18, 0),
      )
      expect(event.formatted_date_range).to eq("AUG 28")
    end
  end

  describe "#time_zone" do
    it "uses the zone named in data" do
      event = build(:event, data: { "time_zone" => "America/Los_Angeles" })

      expect(event.time_zone.tzinfo.identifier).to eq("America/Los_Angeles")
    end

    it "falls back to the app time zone when data has no zone or an unknown one" do
      expect(build(:event, data: {}).time_zone).to eq(Time.zone)
      expect(build(:event, data: { "time_zone" => "Not/AZone" }).time_zone).to eq(Time.zone)
    end
  end

  describe "#format_pill_label" do
    it "returns custom format when present in data" do
      event = build(:event, data: { "format" => "in-person" })
      expect(event.format_pill_label).to eq("IN-PERSON")
    end

    it "defaults to DIGITAL for live_stream" do
      event = build(:event, type_of: :live_stream)
      expect(event.format_pill_label).to eq("DIGITAL")
    end

    it "defaults to CHALLENGE for challenge" do
      event = build(:event, type_of: :challenge)
      expect(event.format_pill_label).to eq("CHALLENGE")
    end

    it "defaults to MEETUP for meetup" do
      event = build(:event, type_of: :meetup)
      expect(event.format_pill_label).to eq("MEETUP")
    end

    it "defaults to CONFERENCE for conference" do
      event = build(:event, type_of: :conference)
      expect(event.format_pill_label).to eq("CONFERENCE")
    end
  end

  describe "#body_html" do
    it "renders body_markdown to processed_html on save and uses it" do
      event = create(:event, description: "Short summary.", body_markdown: "## Agenda\n\n**Bold** plan")
      expect(event.processed_html).to include("<h2")
      expect(event.body_html).to include("<strong>Bold</strong>")
      expect(event.body_html).not_to include("Short summary.")
    end

    it "falls back to the description when body_markdown is blank" do
      event = create(:event, description: "Short summary.", body_markdown: "")
      expect(event.processed_html).to be_nil
      expect(event.body_html).to include("<p>Short summary.</p>")
    end

    it "does not save and reports an error when the markdown fails to parse" do
      event = build(:event, body_markdown: "hello {% gist 123 %}")
      expect(event.save).to be(false)
      expect(event.errors[:body_markdown].join).to include("Invalid Gist link")
    end

    it "excludes body fields from JSON serialization" do
      event = create(:event, body_markdown: "Hello")
      expect(event.as_json.keys).not_to include("body_markdown", "processed_html")
    end

    it "clears processed_html when body_markdown is removed" do
      event = create(:event, body_markdown: "Hello **world**")
      event.update!(body_markdown: "")
      expect(event.reload.processed_html).to be_nil
    end
  end

  describe "owned pages" do
    it "orders markdown pages, embed pages, showcase, and syncs page slugs on rename" do
      event = create(:event, event_name_slug: "summit", event_variation_slug: "v1")
      second = create(:page, event: event, slug: event.page_slug_for("second"), position: 2)
      first = create(:page, event: event, slug: event.page_slug_for("first"), position: 1, show_in_navigation: false)
      embed = create(
        :page,
        event: event,
        slug: event.embed_page_slug_for("schedule"),
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<div>Schedule</div>",
      )

      expect(event.ordered_pages).to eq([first, second])
      expect(event.navigation_pages).to eq([second])
      expect(event.ordered_embed_pages).to eq([embed])
      expect(event.main_page).to be_nil
      expect(event.readme_page?).to be(false)

      readme = create(:page, event: event, slug: event.page_slug_for("readme"), position: 0)
      expect(event.main_page).to eq(readme)
      expect(event.showcase_page).to eq(readme)
      expect(event.readme_page?).to be(true)

      event.update!(event_name_slug: "summit-new", event_variation_slug: "2026")
      expect(readme.reload.slug).to eq("events/summit-new/2026/readme")
      expect(first.reload.slug).to eq("events/summit-new/2026/first")
      expect(embed.reload.slug).to eq("events/summit-new/2026/embed/schedule")

      expect { event.destroy! }.to change(Page, :count).by(-4)
    end

    it "fails event validation instead of raising RecordInvalid on owned page slug collision" do
      event = create(:event, event_name_slug: "summit-src", event_variation_slug: "v1")
      owned = create(:page, event: event, slug: event.page_slug_for("faq"))
      create(:page, slug: "events/summit-dst/v1/faq")

      expect(event.update(event_name_slug: "summit-dst")).to be(false)
      expect(event.errors[:base]).to be_present
      expect(owned.reload.slug).to eq("events/summit-src/v1/faq")
    end

    it "enqueues edge cache purge with owned page and embed fallback paths when updated or destroyed" do
      event = create(:event, published: true, event_name_slug: "purge-evt", event_variation_slug: "2026")
      create(:page, event: event, slug: event.page_slug_for("agenda"), title: "Agenda")
      create(
        :page,
        event: event,
        slug: event.embed_page_slug_for("widget"),
        title: "Widget",
        template: Page::EMBED_HTML_TEMPLATE,
        body_markdown: nil,
        body_html: "<div>Widget</div>",
      )
      allow(EdgeCache::PurgeByKeyWorker).to receive(:perform_async)

      event.update!(published: false)
      expect(EdgeCache::PurgeByKeyWorker).to have_received(:perform_async).with(
        event.record_key,
        contain_exactly(
          "/events/purge-evt/2026",
          "/events/purge-evt/2026/p/agenda",
          "/events/purge-evt/2026/embed/widget?mode=embed",
        ),
      )

      event.update!(event_name_slug: "purge-evt-v2")
      expect(EdgeCache::PurgeByKeyWorker).to have_received(:perform_async).with(
        event.record_key,
        contain_exactly(
          "/events/purge-evt-v2/2026",
          "/events/purge-evt-v2/2026/p/agenda",
          "/events/purge-evt-v2/2026/embed/widget?mode=embed",
          "/events/purge-evt/2026",
          "/events/purge-evt/2026/p/agenda",
          "/events/purge-evt/2026/embed/widget?mode=embed",
        ),
      )

      event.destroy!
      expect(EdgeCache::PurgeByKeyWorker).to have_received(:perform_async).with(
        event.record_key,
        contain_exactly(
          "/events/purge-evt-v2/2026",
          "/events/purge-evt-v2/2026/p/agenda",
          "/events/purge-evt-v2/2026/embed/widget?mode=embed",
        ),
      )
    end
  end

  describe "articles toggle, visibility, and nullify on destroy" do
    it "defaults allow_articles to false" do
      event = create(:event)
      expect(event.allow_articles).to be(false)
    end

    it "evaluates timing and visibility predicates across before, during, and after" do
      upcoming = build(:event, published: true, allow_articles: true,
                               start_time: 2.hours.from_now, end_time: 4.hours.from_now)
      live = build(:event, published: true, allow_articles: true,
                           start_time: 1.hour.ago, end_time: 1.hour.from_now)
      ended = build(:event, published: true, allow_articles: true,
                            start_time: 4.hours.ago, end_time: 2.hours.ago)
      disabled = build(:event, published: true, allow_articles: false,
                               start_time: 1.hour.ago, end_time: 1.hour.from_now)

      expect(upcoming).to have_attributes(upcoming?: true, started?: false, articles_visible?: false)
      expect(live).to have_attributes(started?: true, ended?: false, articles_visible?: true)
      expect(ended).to have_attributes(started?: true, ended?: true, articles_visible?: true)
      expect(disabled).to have_attributes(articles_visible?: false)
    end

    it "evaluates accepting_articles? for regular users vs admins" do
      upcoming = build(:event, published: true, allow_articles: true,
                               start_time: 2.hours.from_now, end_time: 4.hours.from_now)
      live = build(:event, published: true, allow_articles: true,
                           start_time: 1.hour.ago, end_time: 1.hour.from_now)
      ended = build(:event, published: true, allow_articles: true,
                            start_time: 4.hours.ago, end_time: 2.hours.ago)
      draft_live = build(:event, published: false, allow_articles: true,
                                 start_time: 1.hour.ago, end_time: 1.hour.from_now)
      disabled = build(:event, published: true, allow_articles: false,
                               start_time: 1.hour.ago, end_time: 1.hour.from_now)

      expect([upcoming, ended, draft_live].map(&:accepting_articles?)).to all(be(false))
      expect([upcoming, live, ended, draft_live].map { |e| e.accepting_articles?(as_admin: true) }).to all(be(true))
      expect(live.accepting_articles?).to be(true)
      expect(disabled.accepting_articles?(as_admin: true)).to be(false)
    end

    it "returns visible_articles only when allow_articles is true and the event has started" do
      admin = create(:user, :super_admin)
      upcoming = create(:event, published: true, allow_articles: true,
                                start_time: 1.hour.from_now, end_time: 3.hours.from_now)
      published_article = create(:article, user: admin, event: upcoming, published: true)
      draft_article = create(:article, user: admin, event: upcoming, published: false)

      expect(upcoming.visible_articles).to be_empty

      upcoming.update!(start_time: 1.hour.ago, end_time: 1.hour.from_now)
      expect(upcoming.visible_articles).to contain_exactly(published_article)
      expect(upcoming.visible_articles).not_to include(draft_article)

      upcoming.update!(allow_articles: false)
      expect(upcoming.visible_articles).to be_empty
    end

    it "nullifies associated articles without deleting them when destroyed" do
      user = create(:user)
      event = create(:event, published: true, allow_articles: true,
                             start_time: 1.hour.ago, end_time: 1.hour.from_now)
      article = create(:article, user: user, event: event, published: true)

      event.destroy!

      expect(article.reload.event_id).to be_nil
    end
  end

  describe ".active_broadcast_events" do
    let(:memory_store) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(memory_store)
      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
    end

    after do
      MemoryFirstCache.reset_memory_store!
      RequestStore.clear!
    end

    it "caches empty and populated results in RequestStore and MemoryFirstCache and busts on commit" do
      allow(memory_store).to receive(:read).and_call_original

      expect(described_class.active_broadcast_events).to eq([])
      expect(described_class.active_broadcast_events).to eq([])
      RequestStore.clear!
      expect(described_class.active_broadcast_events).to eq([])
      expect(memory_store).to have_received(:read).with(described_class::ACTIVE_BROADCAST_EVENTS_CACHE_KEY).once

      active_event = create(:event, published: true, broadcast_config: :global_broadcast,
                                    start_time: 5.minutes.ago, end_time: 30.minutes.from_now)
      create(:event, published: true, broadcast_config: :no_broadcast,
                     start_time: 5.minutes.ago, end_time: 30.minutes.from_now)

      expect(described_class.active_broadcast_events.map(&:id)).to eq([active_event.id])

      active_event.update!(published: false)
      expect(described_class.active_broadcast_events).to eq([])
    end

    it "ignores request-local values under NullStore" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::NullStore.new)
      RequestStore.store[:active_broadcast_events] = [build(:event)]

      expect(described_class.active_broadcast_events).to eq([])
    end
  end

  describe "#banner_image_url" do
    it "returns the full-resolution banner_image upload rather than the 1600x320 :banner derivative" do
      image_file = fixture_file_upload(Rails.root.join("spec/fixtures/files/800x600.png"), "image/png")
      event = create(
        :event,
        banner_image: image_file,
        data: { "banner_image_url" => "https://example.com/fallback.png" },
      )

      expect(event.banner_image_url).to eq(event.banner_image.url)
      expect(event.banner_image_url).not_to eq(event.banner_image.banner.url)
    end

    it "falls back to data banner_image_url when no banner_image is uploaded" do
      event = build(:event, data: { "banner_image_url" => "https://example.com/fallback.png" })

      expect(event.banner_image_url).to eq("https://example.com/fallback.png")
    end
  end

  describe "archived YouTube replay formatting" do
    it "disables autoplay and drops YouTube live chat for ended events" do
      event = create(
        :event,
        start_time: 2.days.ago,
        end_time: 1.day.ago,
        primary_stream_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        data: { "chat_url" => "https://www.youtube.com/live_chat?v=dQw4w9WgXcQ&embed_domain=example.com" },
      )

      expect(event.primary_stream_url).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ?autoplay=0")
      expect(event.data["chat_url"]).to be_nil
    end

    it "keeps autoplay and YouTube live chat for upcoming events" do
      event = create(
        :event,
        start_time: 1.hour.from_now,
        end_time: 2.hours.from_now,
        primary_stream_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
      )

      expect(event.primary_stream_url).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ?autoplay=1")
      expect(event.data["chat_url"]).to include("youtube.com/live_chat?v=dQw4w9WgXcQ")
    end

    it "rewrites saved autoplay=1 to autoplay=0 when rendering ended replays unless forced_live" do
      event = build(
        :event,
        start_time: 2.days.ago,
        end_time: 1.day.ago,
        primary_stream_url: "https://www.youtube.com/embed/dQw4w9WgXcQ?autoplay=1",
      )

      expect(event.stream_embed_url).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ?autoplay=0")
      expect(event.stream_embed_url(forced_live: true)).to eq("https://www.youtube.com/embed/dQw4w9WgXcQ?autoplay=1")
    end

    it "matches YouTube live chat URLs case-insensitively" do
      expect(described_class.youtube_live_chat_url?("HTTPS://WWW.YOUTUBE.COM/live_chat?v=abc")).to be(true)
      expect(described_class.youtube_live_chat_url?("https://youtube.com/live_chat?v=abc")).to be(true)
      expect(described_class.youtube_live_chat_url?("https://twitch.tv/embed/dev/chat")).to be(false)
    end
  end
end
