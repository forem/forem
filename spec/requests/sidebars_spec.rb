require "rails_helper"

RSpec.describe "Sidebars" do
  def create(name, *traits, **options)
    if name == :user
      return super(:user, :without_profile, *traits, profile_image: nil, **options)
    elsif name == :article
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:with_main_image)
      options[:user] ||= user if defined?(user) && !options.key?(:user) && !options.key?(:user_id)
    end

    super
  end

  describe "GET /sidebars/home" do
    it "includes relevant parts" do
      create(:tag, name: "rubymagoo")
      allow(Settings::General).to receive(:sidebar_tags).and_return(["rubymagoo"])
      get "/sidebars/home"
      expect(response.body).to include("rubymagoo")
    end

    it "does not run the campaign article queries, which the sidebar does not render" do
      allow(Campaign.current).to receive(:count)
      allow(Campaign.current).to receive(:plucked_article_attributes)
      sign_in create(:user)
      get "/sidebars/home"
      expect(Campaign.current).not_to have_received(:count)
      expect(Campaign.current).not_to have_received(:plucked_article_attributes)
    end

    context "when onboarding progress is shown" do
      let(:user) { create(:user) }

      before { allow(Settings::General).to receive(:display_sidebar_onboarding_checklist).and_return(true) }

      it "renders onboarding progress only for recent signed-in users with incomplete items when enabled",
         :aggregate_failures do
        get "/sidebars/home"
        expect(response.body).not_to include("onboarding-progress-card")

        sign_in user
        get "/sidebars/home"
        expect(response.body).to include("onboarding-progress-card")

        allow(Settings::General).to receive(:display_sidebar_onboarding_checklist).and_return(false)
        get "/sidebars/home"
        expect(response.body).not_to include("onboarding-progress-card")

        allow(Settings::General).to receive(:display_sidebar_onboarding_checklist).and_return(true)
        user.update_column(:registered_at, 29.days.ago)
        get "/sidebars/home"
        expect(response.body).not_to include("onboarding-progress-card")

        user.update_column(:registered_at, Time.current)
        checklist = user.onboarding_checklist
        OnboardingChecklist::ITEM_KEYS.each { |key| checklist.complete_item!(key) }
        get "/sidebars/home"
        expect(response.body).not_to include("onboarding-progress-card")
      end
    end

    context "when active discussions exist" do
      let(:tag) { create(:tag, name: "testmagoo") }
      let(:user) { create(:user) }
      let!(:article) do
        create(:article, tag_list: tag.name, last_comment_at: 1.day.ago, language: "en",
                         score: 10, comments_count: 5, created_at: 3.days.ago)
      end

      before do
        article.update_columns(language: "en")
        user.follow(tag)
      end

      it "hides discussions when signed out and queries active discussions efficiently when signed in",
         :aggregate_failures do
        get "/sidebars/home"
        expect(response.body).not_to include("active-discussions")

        UserActivity.find_or_create_by(user_id: user.id)
          .update!(recently_viewed_articles: [[article.id, 1.hour.ago, 60]])
        sign_in user

        page_view_queries = 0
        discussion_queries = []
        callback = lambda do |_name, _started, _finished, _unique_id, payload|
          sql = payload[:sql].to_s
          page_view_queries += 1 if sql.include?('"page_views"')
          discussion_queries << sql if sql.include?('FROM "articles"') && sql.include?("last_comment_at")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/sidebars/home"
        end

        expect(response.body).to include(CGI.escapeHTML(article.title))
        expect(page_view_queries).to eq(0)
        expect(discussion_queries.size).to eq(1)
        expect(discussion_queries.first.scan("published_at >").size).to eq(1)
        expect(discussion_queries.first.scan("published_at <=").size).to eq(1)
      end

      it "filters discussions by featured status, comment thresholds, and tag membership", :aggregate_failures do
        featured_article = create(:article, featured: true)
        high_activity_article = create(:article, language: "en", comments_count: 15, comment_score: 25)
        below_threshold_article = create(:article, language: "en", comments_count: 14, comment_score: 25)
        unviewed_article = create(:article, comments_count: 2)
        plain_article = create(:article, language: "en")
        sign_in user

        get "/sidebars/home"

        expect(response.body).to include(
          CGI.escapeHTML(article.title),
          CGI.escapeHTML(featured_article.title),
          CGI.escapeHTML(high_activity_article.title),
        )
        expect(response.body).not_to include(CGI.escapeHTML(below_threshold_article.title))
        expect(response.body).not_to include(CGI.escapeHTML(unviewed_article.title))
        expect(response.body).not_to include(CGI.escapeHTML(plain_article.title))
      end

      it "includes recently viewed articles only when they have over 1 comment and fall within the activity limit",
         :aggregate_failures do
        multi_comment_article = create(:article, comments_count: 2)
        single_comment_article = create(:article, comments_count: 1)
        sidekiq_perform_enqueued_jobs(only: Users::UpdateUserActivitiesWorker) do
          create(:page_view, user_id: user.id, article_id: multi_comment_article.id)
          create(:page_view, user_id: user.id, article_id: single_comment_article.id)
        end
        sign_in user

        get "/sidebars/home"
        expect(response.body).to include(CGI.escapeHTML(multi_comment_article.title))
        expect(response.body).not_to include(CGI.escapeHTML(single_comment_article.title))

        older_article = create(:article, comments_count: 2)
        recently_viewed = Array.new(SidebarsController::RECENTLY_VIEWED_ARTICLE_LIMIT) do |i|
          [multi_comment_article.id, i.minutes.ago, 60]
        end
        UserActivity.find_or_create_by(user_id: user.id)
          .update!(recently_viewed_articles: recently_viewed + [[older_article.id, 1.day.ago, 60]])

        get "/sidebars/home"
        expect(response.body).to include(CGI.escapeHTML(multi_comment_article.title))
        expect(response.body).not_to include(CGI.escapeHTML(older_article.title))
      end

      it "handles no-tag users with and without OPTIMIZED_TAGGABLE_QUERY", :aggregate_failures do
        user_without_tags = create(:user)
        featured_article = create(:article, featured: true)
        unviewed_article = create(:article, comments_count: 2, score: 10)
        unviewed_article.update_columns(language: "en")
        sign_in user_without_tags

        get "/sidebars/home"
        expect(response.body).to include(CGI.escapeHTML(article.title))

        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with("OPTIMIZED_TAGGABLE_QUERY").and_return("true")

        queries = []
        callback = lambda do |_name, _started, _finished, _unique_id, payload|
          sql = payload[:sql].to_s
          queries << sql if sql.include?('FROM "articles"') && sql.include?("last_comment_at")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get "/sidebars/home"
        end

        expect(response.body).to include(CGI.escapeHTML(featured_article.title))
        expect(response.body).not_to include(CGI.escapeHTML(unviewed_article.title))
        expect(queries.size).to eq(1)
        expect(queries.first).not_to include("tags_array &&")
      end
    end

    context "when upcoming elevated events exist and the feature flag is absent (default)" do
      let(:user) { create(:user) }

      before do
        create(
          :event,
          title: "Elevated Upcoming Event",
          elevated: true,
          published: true,
          start_time: 1.hour.from_now,
          end_time: 2.hours.from_now,
        )
      end

      after do
        FeatureFlag.remove(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG)
      end

      it "hides elevated events and skips Event queries for signed-out and signed-in users", :aggregate_failures do
        expect(FeatureFlag.exist?(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG)).to be(false)
        allow(Event).to receive(:published).and_call_original

        get "/sidebars/home"
        expect(response.body).not_to include("upcoming-events")
        expect(response.body).not_to include("Elevated Upcoming Event")

        sign_in user
        get "/sidebars/home"
        expect(response.body).not_to include("upcoming-events")
        expect(response.body).not_to include("Elevated Upcoming Event")
        expect(Event).not_to have_received(:published)
      end

      it "keeps the third billboard sticky when elevated events are hidden", :aggregate_failures do
        create(:billboard, published: true, approved: true, placement_area: "sidebar_right_third")

        sign_in user
        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        expect(doc.at_css("#upcoming-events")).to be_nil
        sticky_billboard = doc.at_css("#sticky-billboard")
        expect(sticky_billboard).to be_present
        expect(sticky_billboard["class"].to_s.split).to include("sidebar-sticky-element")
      end
    end

    context "when upcoming elevated events exist and the feature flag is enabled for a single user" do
      let(:enabled_user) { create(:user) }
      let(:other_user) { create(:user) }

      before do
        create(
          :event,
          title: "Elevated Upcoming Event",
          elevated: true,
          published: true,
          start_time: 1.hour.from_now,
          end_time: 2.hours.from_now,
        )
      end

      after do
        FeatureFlag.remove(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG)
      end

      it "renders elevated events only for the user enabled via FeatureFlag::Actor", :aggregate_failures do
        FeatureFlag.enable(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG, FeatureFlag::Actor[enabled_user])

        sign_in enabled_user
        get "/sidebars/home"
        expect(response.body).to include("Elevated Upcoming Event")

        sign_in other_user
        get "/sidebars/home"
        expect(response.body).not_to include("Elevated Upcoming Event")

        sign_out other_user
        get "/sidebars/home"
        expect(response.body).not_to include("Elevated Upcoming Event")
      end

      it "renders elevated events only for the user enabled directly via the User actor", :aggregate_failures do
        FeatureFlag.enable(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG, enabled_user)

        sign_in enabled_user
        get "/sidebars/home"
        expect(response.body).to include("Elevated Upcoming Event")

        sign_in other_user
        get "/sidebars/home"
        expect(response.body).not_to include("Elevated Upcoming Event")
      end
    end

    context "when upcoming elevated events exist and the feature flag is enabled globally" do
      let!(:elevated_upcoming_event) do
        create(
          :event,
          title: "Elevated Upcoming Event",
          elevated: true,
          published: true,
          start_time: 1.hour.from_now,
          end_time: 2.hours.from_now,
        )
      end

      before do
        FeatureFlag.enable(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG)
      end

      after do
        FeatureFlag.remove(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG)
      end

      it "includes only elevated upcoming published events and renders contextual livestream details",
         :aggregate_failures do
        create(
          :event,
          title: "Non-Elevated Upcoming Event",
          elevated: false,
          published: true,
          start_time: 1.hour.from_now,
          end_time: 2.hours.from_now,
        )
        create(
          :event,
          title: "Elevated Past Event",
          elevated: true,
          published: true,
          start_time: 2.days.ago,
          end_time: 1.day.ago,
        )
        create(
          :event,
          title: "Unpublished Elevated Event",
          elevated: true,
          published: false,
          start_time: 1.hour.from_now,
          end_time: 2.hours.from_now,
        )

        get "/sidebars/home"

        expect(response.body).to include("Elevated Upcoming Event", "Upcoming Livestreams", "Live Stream")
        expect(response.body).not_to include(
          "Non-Elevated Upcoming Event",
          "Elevated Past Event",
          "Unpublished Elevated Event",
          "sidebar-event-item__cover",
        )
      end

      it "renders the cover image when attached to an elevated event" do
        elevated_upcoming_event.update!(
          cover_image: Rack::Test::UploadedFile.new(
            Rails.root.join("spec/fixtures/files/800x600.png"),
            "image/png",
          ),
        )
        get "/sidebars/home"
        expect(response.body).to include("sidebar-event-item__cover")
        expect(response.body).not_to include("sidebar-event-item__cover--banner")
        expect(response.body).to include(elevated_upcoming_event.cover_image.url)
      end

      it "prefers the wide banner image over cover image and renders rich event details", :aggregate_failures do
        org = create(:organization, name: "DEV Community")
        elevated_upcoming_event.update!(
          organization: org,
          description: "Deep dive into building resilient Rails apps together.",
          data: { "location" => "New York, NY" },
          cover_image: Rack::Test::UploadedFile.new(
            Rails.root.join("spec/fixtures/files/800x600.png"),
            "image/png",
          ),
          banner_image: Rack::Test::UploadedFile.new(
            Rails.root.join("spec/fixtures/files/800x600.png"),
            "image/png",
          ),
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        banner_container = doc.at_css("#upcoming-events .sidebar-event-item__cover--banner")
        expect(banner_container).to be_present
        expect(banner_container.at_css("img")["src"]).to include("banner_image")
        expect(response.body).to include("Deep dive into building resilient Rails apps together.")
        expect(response.body).to include("Hosted by DEV Community")
        expect(response.body).to include("New York, NY")
      end

      it "embeds a muted autoplay video feed for a live stream happening now and promotes it first",
         :aggregate_failures do
        create(
          :event,
          title: "Week-long Challenge",
          type_of: "challenge",
          elevated: true,
          published: true,
          start_time: 2.days.ago,
          end_time: 3.days.from_now,
        )
        create(
          :event,
          title: "Happening Now Stream",
          type_of: "live_stream",
          elevated: true,
          published: true,
          primary_stream_url: "https://www.youtube.com/watch?v=abcdefghijk",
          start_time: 15.minutes.ago,
          end_time: 45.minutes.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        items = doc.css("#upcoming-events .sidebar-event-item")
        expect(items.first["data-live-stream-embed"]).to eq("true")
        expect(items.first.name).to eq("div")
        expect(items.first.text).to include("Happening Now Stream")

        iframes = doc.css("#upcoming-events iframe.sidebar-event-item__iframe")
        expect(iframes.size).to eq(1)
        expect(iframes.first["src"]).to include("youtube.com/embed/abcdefghijk", "autoplay=1", "mute=1")
        expect(response.body).to include(I18n.t("views.main.side.events.watch_full_stream"))
      end

      it "only embeds a video feed for one live stream at a time when multiple live streams are live",
         :aggregate_failures do
        create(
          :event,
          title: "First Live Stream",
          type_of: "live_stream",
          elevated: true,
          published: true,
          primary_stream_url: "https://www.youtube.com/watch?v=firststream",
          start_time: 30.minutes.ago,
          end_time: 30.minutes.from_now,
        )
        create(
          :event,
          title: "Second Live Stream",
          type_of: "live_stream",
          elevated: true,
          published: true,
          primary_stream_url: "https://www.youtube.com/watch?v=secondstrea",
          start_time: 10.minutes.ago,
          end_time: 50.minutes.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        iframes = doc.css("#upcoming-events iframe.sidebar-event-item__iframe")
        expect(iframes.size).to eq(1)
        expect(iframes.first["src"]).to include("firststream")
        expect(response.body).to include("First Live Stream")
        expect(response.body).to include("Second Live Stream")
      end

      it "does not embed a video feed for an upcoming live stream or a live challenge", :aggregate_failures do
        create(
          :event,
          title: "Live Challenge Event",
          type_of: "challenge",
          elevated: true,
          published: true,
          primary_stream_url: "https://www.youtube.com/watch?v=abcdefghijk",
          start_time: 1.hour.ago,
          end_time: 1.day.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        expect(doc.css("#upcoming-events iframe")).to be_empty
      end

      it "shows at most 5 elevated events without an /events link when 5 or fewer exist", :aggregate_failures do
        4.times do |i|
          create(
            :event,
            title: "Elevated Event #{i + 2}",
            elevated: true,
            published: true,
            start_time: (i + 2).hours.from_now,
            end_time: (i + 3).hours.from_now,
          )
        end

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        expect(doc.css("#upcoming-events .sidebar-event-item").size).to eq(5)
        expect(doc.at_css("#upcoming-events .sidebar-events-card__more-link")).to be_nil
      end

      it "caps the sidebar at 5 elevated events and links to /events when more are elevated", :aggregate_failures do
        5.times do |i|
          create(
            :event,
            title: "Elevated Event #{i + 2}",
            elevated: true,
            published: true,
            start_time: (i + 2).hours.from_now,
            end_time: (i + 3).hours.from_now,
          )
        end

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        expect(doc.css("#upcoming-events .sidebar-event-item").size).to eq(5)
        more_link = doc.at_css("#upcoming-events .sidebar-events-card__more-link")
        expect(more_link).to be_present
        expect(more_link["href"]).to eq("/events")
        expect(more_link.text).to include(I18n.t("views.main.side.events.view_all"))
      end

      it "drops event image previews when more than 5 elevated events exist", :aggregate_failures do
        elevated_upcoming_event.update!(
          cover_image: Rack::Test::UploadedFile.new(
            Rails.root.join("spec/fixtures/files/800x600.png"),
            "image/png",
          ),
        )
        5.times do |i|
          create(
            :event,
            title: "Elevated Event #{i + 2}",
            elevated: true,
            published: true,
            start_time: (i + 2).hours.from_now,
            end_time: (i + 3).hours.from_now,
          )
        end

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        expect(doc.css("#upcoming-events .sidebar-event-item").size).to eq(5)
        expect(doc.at_css("#upcoming-events .sidebar-event-item__cover")).to be_nil
      end

      it "lists selected events chronologically, soonest first, regardless of priority_elevation",
         :aggregate_failures do
        create(
          :event,
          title: "Later Priority Event",
          elevated: true,
          priority_elevation: true,
          published: true,
          start_time: 5.days.from_now,
          end_time: 6.days.from_now,
        )
        create(
          :event,
          title: "Earlier Priority Event",
          elevated: true,
          priority_elevation: true,
          published: true,
          start_time: 2.days.from_now,
          end_time: 3.days.from_now,
        )
        create(
          :event,
          title: "Second Regular Event",
          elevated: true,
          priority_elevation: false,
          published: true,
          start_time: 3.hours.from_now,
          end_time: 4.hours.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        titles = doc.css("#upcoming-events .sidebar-event-item__title").map { |node| node.text.strip }
        expect(titles).to eq(
          [
            "Elevated Upcoming Event",
            "Second Regular Event",
            "Earlier Priority Event",
            "Later Priority Event",
          ],
        )
      end

      it "keeps priority_elevation events in the top 5 even when 5 earlier regular elevated events exist",
         :aggregate_failures do
        4.times do |i|
          create(
            :event,
            title: "Regular Event #{i + 2}",
            elevated: true,
            published: true,
            start_time: (i + 2).hours.from_now,
            end_time: (i + 3).hours.from_now,
          )
        end
        create(
          :event,
          title: "Far Future Priority Event",
          priority_elevation: true,
          published: true,
          start_time: 14.days.from_now,
          end_time: 15.days.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        titles = doc.css("#upcoming-events .sidebar-event-item__title").map { |node| node.text.strip }
        expect(titles.size).to eq(5)
        expect(titles.last).to eq("Far Future Priority Event")
        expect(doc.at_css("#upcoming-events .sidebar-events-card__more-link")).to be_present
      end

      it "gives video embed privilege to a priority_elevation live stream over a regular live stream",
         :aggregate_failures do
        create(
          :event,
          title: "Earlier Regular Live Stream",
          type_of: "live_stream",
          elevated: true,
          priority_elevation: false,
          published: true,
          primary_stream_url: "https://www.youtube.com/watch?v=regularlive",
          start_time: 30.minutes.ago,
          end_time: 30.minutes.from_now,
        )
        create(
          :event,
          title: "Priority Live Stream",
          type_of: "live_stream",
          elevated: true,
          priority_elevation: true,
          published: true,
          primary_stream_url: "https://www.youtube.com/watch?v=priorityliv",
          start_time: 10.minutes.ago,
          end_time: 50.minutes.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        titles = doc.css("#upcoming-events .sidebar-event-item__title").map { |node| node.text.strip }
        expect(titles.first).to eq("Priority Live Stream")

        iframes = doc.css("#upcoming-events iframe.sidebar-event-item__iframe")
        expect(iframes.size).to eq(1)
        expect(iframes.first["src"]).to include("priorityliv")
      end

      it "prioritizes a currently streaming elevated live stream above priority_elevation events",
         :aggregate_failures do
        create(
          :event,
          title: "Priority Flagship Event",
          type_of: "challenge",
          priority_elevation: true,
          published: true,
          start_time: 1.day.ago,
          end_time: 10.days.from_now,
        )
        create(
          :event,
          title: "Regular Live Stream",
          type_of: "live_stream",
          elevated: true,
          priority_elevation: false,
          published: true,
          primary_stream_url: "https://www.youtube.com/watch?v=regularlive",
          start_time: 15.minutes.ago,
          end_time: 45.minutes.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        titles = doc.css("#upcoming-events .sidebar-event-item__title").map { |node| node.text.strip }
        expect(titles.first(2)).to eq(["Regular Live Stream", "Priority Flagship Event"])

        iframes = doc.css("#upcoming-events iframe.sidebar-event-item__iframe")
        expect(iframes.size).to eq(1)
        expect(iframes.first["src"]).to include("regularlive")
      end

      it "places a currently streaming elevated live stream first even when 5 priority_elevation events exist",
         :aggregate_failures do
        5.times do |i|
          create(
            :event,
            title: "Priority Event #{i + 1}",
            type_of: "challenge",
            priority_elevation: true,
            published: true,
            start_time: (i + 1).days.from_now,
            end_time: (i + 2).days.from_now,
          )
        end
        create(
          :event,
          title: "Currently Streaming Elevated Event",
          type_of: "live_stream",
          elevated: true,
          priority_elevation: false,
          published: true,
          primary_stream_url: "https://www.youtube.com/watch?v=streamingnw",
          start_time: 5.minutes.ago,
          end_time: 55.minutes.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        titles = doc.css("#upcoming-events .sidebar-event-item__title").map { |node| node.text.strip }
        expect(titles).to eq(
          [
            "Currently Streaming Elevated Event",
            "Priority Event 1",
            "Priority Event 2",
            "Priority Event 3",
            "Priority Event 4",
          ],
        )
        expect(doc.at_css("#upcoming-events .sidebar-events-card__more-link")).to be_present
      end

      it "lists a sooner regular elevated live stream that is not yet streaming above later priority_elevation events",
         :aggregate_failures do
        create(
          :event,
          title: "Priority Flagship Event",
          type_of: "challenge",
          priority_elevation: true,
          published: true,
          start_time: 5.days.from_now,
          end_time: 10.days.from_now,
        )

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        titles = doc.css("#upcoming-events .sidebar-event-item__title").map { |node| node.text.strip }
        expect(titles).to eq(["Elevated Upcoming Event", "Priority Flagship Event"])
        expect(doc.css("#upcoming-events iframe")).to be_empty
      end

      it "renders contextual headline 'Live and Upcoming Challenges' when both live and upcoming challenges exist" do
        elevated_upcoming_event.update!(type_of: "challenge")
        create(:event, title: "Live Challenge Event", type_of: "challenge", elevated: true, published: true,
                       start_time: 1.hour.ago, end_time: 1.day.from_now)
        get "/sidebars/home"
        expect(response.body).to include("Live and Upcoming Challenges")
        expect(response.body).to include("Challenge")
        expect(response.body).to include("LIVE")
      end

      it "renders contextual headline 'Live and Upcoming Events' when different event types exist with one live" do
        create(:event, title: "Live Challenge Event", type_of: "challenge", elevated: true, published: true,
                       start_time: 1.hour.ago, end_time: 1.day.from_now)
        get "/sidebars/home"
        expect(response.body).to include("Live and Upcoming Events")
        expect(response.body).to include("Challenge")
        expect(response.body).to include("Live Stream")
      end

      it "places the events card last in the sidebar and makes it the sticky element", :aggregate_failures do
        create(:tag, name: "rubymagoo")
        allow(Settings::General).to receive(:sidebar_tags).and_return(["rubymagoo"])
        create(:billboard, published: true, approved: true, placement_area: "sidebar_right_third")

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        aside = doc.at_css("aside#sidebar-additional")
        children = aside.element_children
        expect(children.last["id"]).to eq("upcoming-events")
        expect(children.last["class"].to_s.split).to include("sidebar-sticky-element")

        sticky_billboard = doc.at_css("#sticky-billboard")
        expect(sticky_billboard).to be_present
        expect(sticky_billboard["class"].to_s.split).not_to include("sidebar-sticky-element")
      end

      it "keeps the third billboard sticky when the flag is enabled but no upcoming elevated events exist",
         :aggregate_failures do
        elevated_upcoming_event.destroy!
        create(:billboard, published: true, approved: true, placement_area: "sidebar_right_third")

        get "/sidebars/home"

        doc = Nokogiri::HTML.fragment(response.body)
        expect(doc.at_css("#upcoming-events")).to be_nil
        sticky_billboard = doc.at_css("#sticky-billboard")
        expect(sticky_billboard).to be_present
        expect(sticky_billboard["class"].to_s.split).to include("sidebar-sticky-element")
      end
    end

    context "with query caching enabled" do
      let(:memory_store) { ActiveSupport::Cache.lookup_store(:memory_store) }

      before do
        allow(Rails).to receive(:cache).and_return(memory_store)
        allow(memory_store).to receive(:fetch).and_call_original
        Rails.cache.clear
        FeatureFlag.enable(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG)
      end

      after do
        FeatureFlag.remove(SidebarsController::ELEVATED_EVENTS_SIDEBAR_FLAG)
        Rails.cache.clear
      end

      it "caches upcoming elevated events and does not query database repeatedly", :aggregate_failures do
        create(
          :event,
          title: "Cached Elevated Event",
          elevated: true,
          published: true,
          start_time: 1.hour.from_now,
          end_time: 2.hours.from_now,
        )

        # First hit should call the block and query DB
        get "/sidebars/home"
        expect(memory_store).to have_received(:fetch).with("upcoming_elevated_events", expires_in: 5.minutes).once
        expect(response.body).to include("Cached Elevated Event")

        # Second hit should fetch from cache and avoid DB hit
        allow(Event).to receive(:published).and_call_original
        get "/sidebars/home"
        expect(memory_store).to have_received(:fetch).with("upcoming_elevated_events", expires_in: 5.minutes).twice
        expect(Event).not_to have_received(:published)
        expect(response.body).to include("Cached Elevated Event")
      end
    end
  end

  describe "gems to give" do
    let(:heading) { I18n.t("views.sidebars.gems_to_give.count", count: 3) }

    before do
      FeatureFlag.add(:community_favorites)
      FeatureFlag.enable(:community_favorites)
    end

    after { FeatureFlag.remove(:community_favorites) }

    it "reminds a member who earned gems that they have some to give", :aggregate_failures do
      sign_in create(:user, earned_favorites_count: 3)
      get "/sidebars/home"
      expect(response.body).to include(heading)
      expect(response.body).to include("/dashboard/gems")
    end

    it "does not show the card to a member with no gems to give" do
      sign_in create(:user)
      get "/sidebars/home"
      expect(response.body).not_to include("sidebar-gems-to-give")
    end

    it "shows a community leader what's left of their daily allowance", :aggregate_failures do
      allow(Settings::UserExperience).to receive(:community_leader_l1_favorite_allowance).and_return(4)
      sign_in create(:user, :community_leader_level_1, earned_favorites_count: 3)
      get "/sidebars/home"
      expect(response.body).to include(I18n.t("views.sidebars.gems_to_give.curator.count", count: 4))
      expect(response.body).to include("/curation")
    end

    it "does not show the card to an unmetered curator" do
      sign_in create(:user, :admin, :community_leader_level_1)
      get "/sidebars/home"
      expect(response.body).not_to include("sidebar-gems-to-give")
    end
  end
end
