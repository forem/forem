# spec/requests/stories_index_spec.rb

require "rails_helper"

RSpec.describe "StoriesIndex" do
  let(:user) { create(:user) }
  let(:org) { create(:organization) }

  def create(name, *traits, **options)
    return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

    if name == :article
      options[:user] ||= user unless options.key?(:user_id)
      options[:with_tags] = false unless options.key?(:tag_list) || options.key?(:tags) || options.key?(:with_tags)
      options[:with_main_image] = false unless options.key?(:main_image) || options.key?(:with_main_image)
    end
    super
  end

  def create_list(name, amount, *traits, **options)
    return Array.new(amount) { create(name, *traits, **options) } if %i[user article].include?(name)

    super
  end

  it "redirects to the lowercase route", :aggregate_failures do
    get "/Bad_name"
    expect(response).to have_http_status(:moved_permanently)
    expect(response).to redirect_to("/bad_name")

    get "/Bad_name?i=i"
    expect(response).to have_http_status(:moved_permanently)
    expect(response).to redirect_to("/bad_name?i=i")
  end

  describe "GET stories index" do
    it "treats a non-scalar page param as the first page" do
      get "/", params: { page: [2] }

      expect(response).to have_http_status(:ok)
    end

    it "preserves the configured Discover preload for visibility acknowledgements" do
      sign_in user
      allow(Settings::UserExperience).to receive(:feed_strategy).and_return("configured")
      get root_path

      preloads = Nokogiri::HTML(response.body).css('link[rel="preload"]').pluck("href")
      expect(preloads).to include("/stories/feed/?page=1&type_of=discover")
      expect(preloads).to include("/sidebars/home")
    end

    it "preserves the basic Discover preload" do
      sign_in user
      allow(Settings::UserExperience).to receive(:feed_strategy).and_return("basic")
      get root_path

      preloads = Nokogiri::HTML(response.body).css('link[rel="preload"]').pluck("href")
      expect(preloads).to include("/stories/feed/?page=1&type_of=discover")
    end

    it "redirects www to non-www if ENV var set" do
      allow(ApplicationConfig).to receive(:[]).with("REDIRECT_WWW_TO_ROOT").and_return("true")
      get "http://www.example.com/"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to("http://example.com/")
    end

    it "does not redirect www to non-www if ENV var not set" do
      get "http://www.example.com/"
      expect(response).to have_http_status(:ok)
    end

    it "renders head content if present" do
      allow(Settings::UserExperience).to receive(:head_content).and_return("head content")
      get "/"
      expect(response.body).to include("head content")
    end

    it "redirects unfound subforem to root if ENV var set" do
      allow(ApplicationConfig).to receive(:[]).with("REDIRECT_WWW_TO_ROOT").and_return("true")
      allow(Subforem).to receive_messages(cached_id_by_domain: nil, cached_root_domain: "example.com")
      get "http://not-found.example.com"
      expect(response).to have_http_status(:moved_permanently)
      expect(response).to redirect_to("http://example.com/")
    end

    it "does not redirect an unfound subforem if it is a custom organization domain" do
      ENV["REDIRECT_WWW_TO_ROOT"] = "true"
      create(:organization, custom_domain: "mlh.example.com")
      allow(Subforem).to receive_messages(cached_id_by_domain: nil, cached_root_domain: "example.com")

      get "http://mlh.example.com"
      expect(response).not_to redirect_to("http://example.com/")
      ENV["REDIRECT_WWW_TO_ROOT"] = nil
    end

    it "does not redirect found subforem to root if ENV var set" do
      ENV["REDIRECT_WWW_TO_ROOT"] = "true" # stubbing doesn't work properly here
      allow(Subforem).to receive_messages(cached_id_by_domain: 1, cached_root_domain: "example.com")
      get "http://found.example.com"
      expect(response).to have_http_status(:ok)
      expect(response).not_to redirect_to("http://example.com/")
      ENV["REDIRECT_WWW_TO_ROOT"] = nil
    end

    context "with REDIRECT_ALL_SUBFOREMS_TO_DEFAULT enabled" do
      before do
        stub_const("ENV", ENV.to_h.merge("REDIRECT_ALL_SUBFOREMS_TO_DEFAULT" => "true"))
        allow(Subforem).to receive_messages(
          cached_root_domain: "example.com",
          cached_root_id: 1,
          cached_default_domain: "default.example.com",
          cached_default_id: 3,
        )
      end

      it "redirects a registered subforem to the default domain" do
        allow(Subforem).to receive(:cached_id_by_domain).with("found.example.com").and_return(2)
        get "http://found.example.com"
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to("http://default.example.com/")
      end

      it "redirects an unregistered subforem to the default domain" do
        allow(Subforem).to receive(:cached_id_by_domain).with("not-found.example.com").and_return(nil)
        get "http://not-found.example.com"
        expect(response).to have_http_status(:moved_permanently)
        expect(response).to redirect_to("http://default.example.com/")
      end

      it "does not redirect a custom organization domain" do
        create(:organization, custom_domain: "mlh.forem.wtf")
        allow(Subforem).to receive(:cached_id_by_domain).with("mlh.forem.wtf").and_return(nil)
        get "http://mlh.forem.wtf"
        expect(response).not_to redirect_to("http://default.example.com/")
      end

      it "does not redirect the default subforem domain itself" do
        allow(Subforem).to receive(:cached_id_by_domain).with("default.example.com").and_return(3)
        get "http://default.example.com"
        expect(response).to have_http_status(:ok)
        expect(response).not_to redirect_to("http://default.example.com/")
      end

      it "does not emit URL jwt login or a cross-domain auth_pass/iframe for signed-out default domain visitors" do
        allow(Subforem).to receive(:cached_id_by_domain).with("default.example.com").and_return(3)
        get "http://default.example.com"
        expect(response.body).not_to include("authenticateUser(paramToken)")
        expect(response.body).not_to include("/auth_pass/iframe")
      end

      it "emits same-origin auth_pass/iframe for signed-in visitors on the default domain" do
        allow(Subforem).to receive(:cached_id_by_domain).with("default.example.com").and_return(3)
        sign_in create(:user)
        get "http://default.example.com"
        expect(response.body).to include("iframe.src = '/auth_pass/iframe?passed_domain=")
      end
    end

    context "when General settings has a resized logo" do
      before do
        allow(Settings::General).to receive(:resized_logo).and_return("default.png")
      end

      it "renders the resized logo" do
        get "/"
        expect(response.body).to include("site-logo")
        expect(response.body).to include("default.png")
      end
    end

    context "when General settings does not have a resized logo" do
      before do
        allow(Settings::General).to receive(:resized_logo).and_return(nil)
      end

      it "renders the community name" do
        get "/"
        expect(response.body).to include("DEV(local)")
      end
    end

    it "renders topbar styles if Settings::UserExperience.accent_background_color_hex is set" do
      allow(Settings::UserExperience).to receive(:accent_background_color_hex).and_return("#000000")
      get "/"
      expect(response.body).to include("body:not(.dark-theme) #topbar {background")
    end

    it "does not render topbar styles if Settings::UserExperience.accent_background_color_hex is not set" do
      allow(Settings::UserExperience).to receive(:accent_background_color_hex).and_return(nil)
      get "/"
      expect(response.body).not_to include("body:not(.dark-theme) #topbar {background")
    end

    it "renders bottom of body content if present" do
      allow(Settings::UserExperience).to receive(:bottom_of_body_content).and_return("bottom of body content")
      get "/"
      expect(response.body).to include("bottom of body content")
    end

    it "renders page with article list and proper attributes", :aggregate_failures do
      article = create(:article, featured: true)
      navigation_link = create(:navigation_link)

      get "/"
      expect(response.body).to include(CGI.escapeHTML(article.title))
      renders_ga_tracking_fields
      renders_proper_description
      renders_min_read_time
      renders_proper_sidebar(navigation_link)
    end

    it "Does not render article with [Boost] as the title" do
      boost_article = create(:article, title: "[Boost]", score: 1000, featured: true,
                                       type_of: "status", body_markdown: "", main_image: "")
      non_boost_article = create(:article, title: "Not a boost article", score: 1000, featured: true)

      get "/"
      expect(response.body).not_to include(CGI.escapeHTML(boost_article.title))
      expect(response.body).to include(CGI.escapeHTML(non_boost_article.title))
    end

    it "doesn't render a featured scheduled article" do
      article = create(:article, featured: true, published_at: 1.hour.from_now)
      get "/"
      expect(response.body).not_to include(CGI.escapeHTML(article.title))
    end

    it "renders a favorited (gemmed) article even if below home feed minimum score" do
      allow(Settings::UserExperience).to receive(:home_feed_minimum_score).and_return(50)
      favorited_article = create(:article, score: 5, favorited_by_user: create(:user), favorited_at: Time.current)
      unfavorited_low_score = create(:article, score: 5, featured: false, favorited_by_user: nil)

      get "/"

      expect(response.body).to include(CGI.escapeHTML(favorited_article.title))
      expect(response.body).not_to include(CGI.escapeHTML(unfavorited_low_score.title))
    end

    def renders_proper_description
      expect(response.body).to include(Settings::Community.community_description)
    end

    def renders_min_read_time
      expect(response.body).to include("min read")
    end

    def renders_proper_sidebar(navigation_link)
      expect(response.body).to include(CGI.escapeHTML(navigation_link.name))
    end

    def renders_ga_tracking_fields
      expect(response.body).to include("data-ga-tracking=\"#{Settings::General.ga_tracking_id}\"")
      expect(response.body).to include("data-ga4-tracking-id=\"#{Settings::General.ga_analytics_4_id}\"")
    end

    it "renders registration page if the Forem instance is private" do
      allow(Settings::UserExperience).to receive(:public).and_return(false)
      allow(Authentication::Providers).to receive(:enabled).and_return(%i[github twitter])

      get root_path
      expect(response.body).to include("Continue with GitHub")
      expect(response.body).to include("Continue with Twitter")
    end

    it "renders a landing page if one is active and if the site config is set to private" do
      allow(Settings::UserExperience).to receive(:public).and_return(false)
      create(:page, title: "This is a landing page!", landing_page: true)

      get root_path
      expect(response.body).to include("This is a landing page!")
    end

    it "renders published and approved billboards across sidebar, hero, and footer placements and omits unapproved ads",
       :aggregate_failures do
      allow(FeatureFlag).to receive(:enabled?).with(:hero_billboard).and_return(true)
      ads = %w[sidebar_right sidebar_right_second sidebar_right_third home_hero footer].map do |area|
        create(:billboard, published: true, approved: true, placement_area: area, organization: org)
      end
      unapproved = create(:billboard, published: true, approved: false, placement_area: "feed_first",
                                      organization: org)

      get "/"
      ads.each { |ad| expect(response.body).to include(ad.processed_html) }
      expect(response.body).not_to include(unapproved.processed_html)
    end

    it "renders billboards hidden when their placement area is hidden by default", :aggregate_failures do
      ad = create(:billboard, published: true, approved: true, placement_area: "sidebar_right",
                              organization: org)
      BillboardPlacementAreaConfig.create!(placement_area: "sidebar_right", hidden_by_default: true)

      get "/"
      expect(response.body).to include(ad.processed_html)
      expect(response.body).to include('data-placement-area="sidebar_right" data-placement-hidden="true"')
      queue_stub_position = response.body.index("window.Forem.queuedBillboardPlacementReveals")
      expect(queue_stub_position).to be_present
      expect(queue_stub_position).to be < response.body.index('id="page-content"')
    end

    it "renders only one billboard per placement" do
      billboard = create(:billboard, published: true, approved: true, placement_area: "sidebar_right",
                                     organization: org)
      second_billboard = create(:billboard, published: true, approved: true, placement_area: "sidebar_right",
                                            organization: org)

      get "/"
      expect(response.body).to include(billboard.processed_html).or(include(second_billboard.processed_html))
      expect(response.body).to include("crayons-card crayons-card--secondary crayons-bb").once
      expect(response.body).to include("sponsorship-dropdown-trigger-").once
    end

    it "does not set cache-related headers if private" do
      allow(Settings::UserExperience).to receive(:public).and_return(false)
      get "/"
      expect(response).to have_http_status(:ok)

      expect(response.headers["X-Accel-Expires"]).to be_nil
      expect(response.headers["Cache-Control"]).not_to eq("public, no-cache")
      expect(response.headers["Surrogate-Key"]).to be_nil
    end

    it "renders social media handles if set" do
      allow(Settings::General).to receive(:social_media_handles)
        .and_return({ twitter: "twix", facebook: "fb", linkedin: "lnkdn", youtube: "whytube" })
      get "/"
      expect(response.body).to include("x.com/twix")
      expect(response.body).to include("facebook.com/fb")
      expect(response.body).to include("linkedin.com/in/lnkdn")
      expect(response.body).to include("youtube.com/@whytube")
    end

    it "sets correct cache headers", :aggregate_failures do
      get "/"

      expect(response).to have_http_status(:ok)
      sets_fastly_headers
      sets_nginx_headers
    end

    it "sets dedicated surrogate keys on timeframe and latest feeds", :aggregate_failures do
      story = create(:article, score: 25, published: true)

      get "/top/week"
      expect(response.headers["Surrogate-Key"].split).to include(
        "main_app_home_page", "stories-top-week", story.record_key
      )

      get "/latest"
      expect(response.headers["Surrogate-Key"].split).to include(
        "main_app_home_page", "stories-latest", story.record_key
      )
    end

    context "when auth state is desynced with remember_user_token cookie" do
      it "unsets surrogate control headers when remember_user_token is present but user is signed out" do
        cookies["remember_user_token"] = "invalid_or_expired_token"
        get "/"

        expect(response).to have_http_status(:ok)
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).not_to eq("public, no-cache")
      end

      it "unsets surrogate control headers when remember_user_token is absent but user is signed in" do
        user = create(:user)
        sign_in user
        # Explicitly remove remember_user_token cookie to simulate session-only auth
        cookies.delete("remember_user_token")

        get "/"

        expect(response).to have_http_status(:ok)
        expect(response.headers["Surrogate-Control"]).to be_nil
        expect(response.headers["Cache-Control"]).not_to eq("public, no-cache")
      end
    end

    context "with the onboarding task card" do
      before { sign_in create(:user) }

      it "renders the task card by default" do
        get "/"

        expect(response.body).to include("onboarding-task-card")
      end

      it "does not render the task card when :hide_onboarding_task_card is enabled" do
        allow(FeatureFlag).to receive(:enabled?).and_call_original
        allow(FeatureFlag).to receive(:enabled?).with(:hide_onboarding_task_card).and_return(true)

        get "/"

        expect(response.body).not_to include("onboarding-task-card")
      end
    end

    def sets_fastly_headers
      expected_surrogate_key_headers = %w[main_app_home_page]
      expect(response.headers["Surrogate-Key"].split(", ")).to match_array(expected_surrogate_key_headers)
      expect(response.headers["Surrogate-Control"]).to eq("max-age=60, stale-while-revalidate=60, stale-if-error=86400")
    end

    def sets_nginx_headers
      expect(response.headers["X-Accel-Expires"]).to eq("60")
    end

    it "shows default meta keywords if set" do
      allow(Settings::General).to receive(:meta_keywords).and_return({ default: "cool developers, civil engineers" })
      get "/"
      expect(response.body).to include("<meta name=\"keywords\" content=\"cool developers, civil engineers\">")
    end

    it "does not show default meta keywords if not set" do
      allow(Settings::General).to receive(:meta_keywords).and_return({ default: "" })
      get "/"
      expect(response.body).not_to include(
        "<meta name=\"keywords\" content=\"cool developers, civil engineers\">",
      )
    end

    it "shows only one cover if basic feed style" do
      create_list(:article, 3, featured: true, score: 20, main_image: "https://example.com/image.jpg")

      allow(Settings::UserExperience).to receive(:feed_style).and_return("basic")
      get "/"
      expect(response.body.scan(/(?=class="crayons-article__cover crayons-article__cover__image__feed)/).count).to be 1
    end

    it "shows multiple cover images if rich feed style" do
      create_list(:article, 3, featured: true, score: 20, main_image: "https://example.com/image.jpg")

      allow(Settings::UserExperience).to receive(:feed_style).and_return("rich")
      get "/"
      # rubocop:disable Layout/LineLength
      expect(response.body.scan(/(?=class="crayons-article__cover crayons-article__cover__image__feed)/).count).to be > 1
      # rubocop:enable Layout/LineLength
    end

    context "with campaign hero" do
      let!(:hero_html) do
        create(
          :html_variant,
          group: "campaign",
          name: "hero",
          html: "<em>#{Faker::Book.title}'s</em>",
          published: true,
          approved: true,
        )
      end

      it "displays hero html only when configured and approved", :aggregate_failures do
        allow(Settings::Campaign).to receive(:hero_html_variant_name).and_return("hero")
        get root_path
        expect(response.body).to include(hero_html.html)

        allow(Settings::Campaign).to receive(:hero_html_variant_name).and_return("")
        get root_path
        expect(response.body).not_to include(hero_html.html)

        allow(Settings::Campaign).to receive(:hero_html_variant_name).and_return("hero")
        hero_html.update_column(:approved, false)
        get root_path
        expect(response.body).not_to include(hero_html.html)
      end
    end

    context "with default_locale configured to fr" do
      before do
        allow(Settings::UserExperience).to receive(:default_locale).and_return("fr")
        get "/"
      end

      it "names proper locale" do
        expect(I18n.locale).to eq(:fr)
      end

      it "has proper locale content on page" do
        expect(response.body).to include("Recherche")
      end
    end
  end

  describe "GET stories index with timeframe" do
    describe "/latest" do
      let!(:low_score) { create(:article, score: Settings::UserExperience.home_feed_minimum_score - 50) }

      before do
        create_list(:article, 3, score: Settings::UserExperience.home_feed_minimum_score + 1)
      end

      it "renders Relevant link, signed-out notice, and filters out low-score posts", :aggregate_failures do
        get "/latest"

        expect(response.body).to include('<a data-text="Relevant" href="/"')
        expect(response.body).to include("Some latest posts are only visible for members")
        expect(response.body).to match(/Sign in.*to see all latest/)
        expect(response.body).not_to include(low_score.title)
      end
    end

    describe "/top/week" do
      it "includes a link to Relevant", :aggregate_failures do
        get "/top/week"

        expected_tag = "<a data-text=\"Relevant\" href=\"/\""
        expect(response.body).to include(expected_tag)
      end
    end

    describe "/curated" do
      let(:leader) { create(:user) }
      let!(:favorited_article) { create(:article, favorited_by_user: leader, favorited_at: Time.current) }

      it "renders the curated feed with 200 OK and sidebar containers" do
        get "/curated"

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(favorited_article.title))
        expect(response.body).to include('id="sidebar-wrapper-left"')
        expect(response.body).to include('id="sidebar-wrapper-right"')
      end

      it "renders preload tags for curated feed and sidebar when signed in" do
        sign_in leader
        get "/curated"

        expect(response).to have_http_status(:ok)
        expect(response.body).to include('id="sidebar-wrapper-left"')
        expect(response.body).to include('id="sidebar-wrapper-right"')
        expect(response.body).to include('href="/stories/feed/?page=1&type_of=curated"')
        expect(response.body).to include('href="/sidebars/home"')
      end
    end
  end

  describe "GET locale index" do
    it "names proper locale" do
      get "/locale/fr"
      expect(I18n.locale).to eq(:fr)
    end

    it "has proper locale content on page" do
      get "/locale/fr"
      expect(response.body).to include("Recherche")
    end

    it "uses fallback locale if invalid locale passed" do
      get "/locale/fake"
      expect(I18n.locale).to eq(:en)
    end
  end

  describe "GET podcast index" do
    it "renders page with proper header" do
      podcast = create(:podcast)
      create(:podcast_episode, podcast: podcast)
      get "/#{podcast.slug}"
      expect(response.body).to include(podcast.title)
    end
  end

  describe "Middleware: SetSubforem" do
    context "when passed_domain param is provided" do
      it "calls Subforem.cached_id_by_domain with the passed domain" do
        allow(Subforem).to receive(:cached_id_by_domain).and_call_original
        allow(Subforem).to receive(:cached_default_id).and_return(999)
        get "/", params: { passed_domain: "sub.mysite.com" }
        # This ensures that the subforem logic tries to use "sub.mysite.com"
        expect(Subforem).to have_received(:cached_id_by_domain).with("sub.mysite.com")
      end
    end

    context "when host is a subdomain" do
      it "removes session and remember_user_token cookies from the response" do
        # Make sure you have an ApplicationConfig["SESSION_KEY"] defined
        # in your test environment
        # allow(ApplicationConfig).to receive(:[]).with("SESSION_KEY").and_return("_session_key")

        get "/", headers: { "Host" => "sub.example.com" }

        # "Set-Cookie" won't exist if the middleware has deleted it
        # or you might see a blank or partial string. Let's just confirm it's not present:
        expect(response.headers["Set-Cookie"].to_s).not_to include(ENV.fetch("SESSION_KEY", nil).to_s)
        expect(response.headers["Set-Cookie"].to_s).not_to include("remember_user_token")
      end
    end
  end

  describe "GET /:username with a non-HTML Accept header" do
    let(:user) { create(:user) }

    it "returns a 404 that cannot be edge cached for browsers" do
      get "/#{user.username}", headers: { "Accept" => "application/json" }

      expect(response).to have_http_status(:not_found)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Surrogate-Control"]).to be_nil
      expect(response.headers["Vary"]).to include("Accept")
    end
  end

  describe "GET /:username flagged state isolation on cached profile path" do
    let(:user) { create(:user) }

    it "does not query user flag reactions for signed-out or signed-in visitors" do
      flagger = create(:user, :trusted)
      create(:vomit_reaction, user: flagger, reactable: user)

      reaction_queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        reaction_queries << payload[:sql] if payload[:sql].include?('FROM "reactions"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get "/#{user.username}"
        sign_in flagger
        get "/#{user.username}"
      end

      expect(response).to have_http_status(:ok)
      expect(reaction_queries.grep(/"reactable_type" = 'User'/)).to be_empty
      expect(response.body).not_to include("data-is-user-flagged")
    end
  end

  describe "GET /:username story list reaction preloading" do
    let(:user) { create(:user) }
    let!(:article) { create(:article, user: user, published: true) }

    it "renders the profile without preloading distinct reaction categories" do
      create(:reaction, reactable: article, category: "like")
      distinct_category_queries = []
      callback = lambda do |_name, _start, _finish, _id, payload|
        distinct_category_queries << payload[:sql] if payload[:sql].include?("distinct(reactions.category)")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get "/#{user.username}" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(article.title)
      expect(distinct_category_queries).to be_empty
    end

    it "fetches story reaction counts in one cache round-trip" do
      other_article = create(:article, user: user, published: true)
      create(:reaction, reactable: article, category: "like")
      create(:reaction, reactable: other_article, category: "unicorn")
      [article, other_article].each { |story| story.update_column(:public_reactions_count, 1) }

      allow(Rails.cache).to receive(:read_multi).and_call_original
      allow(Rails.cache).to receive(:fetch).and_call_original
      get "/#{user.username}"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("sparkle-heart", "multi-unicorn")
      expect(Rails.cache).to have_received(:read_multi)
        .with(a_string_starting_with("reaction_counts_for_reactable"), any_args).once
      expect(Rails.cache).not_to have_received(:fetch).with(/reaction_counts_for_reactable/, anything)
    end

    it "does not query organizations once per org story when signed out", :aggregate_failures do
      org = create(:organization)
      count_org_queries = lambda do
        org_queries = 0
        callback = lambda do |*, payload|
          org_queries += 1 if payload[:sql].include?("FROM \"organizations\"")
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get "/#{user.username}" }
        org_queries
      end

      create(:article, user: user, organization: org, published: true)
      # Warm-up render: the first request pays one-off lookups unrelated to stories.
      count_org_queries.call
      baseline = count_org_queries.call
      expect(response).to have_http_status(:ok)

      create_list(:article, 2, user: user, organization: org, published: true)
      2.times { create(:article, user: user, organization: create(:organization), published: true) }

      expect(count_org_queries.call).to be <= baseline
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(CGI.escapeHTML(org.name))
    end
  end

  describe "edge-cached pages with a pending flash message" do
    let(:user) { create(:user) }
    let(:reset_notice) { I18n.t("devise.passwords.reset_instructions_sent") }

    {
      "GET /:username" => ->(user) { "/#{user.username}" },
      "GET / (home page)" => ->(_user) { "/" }
    }.each do |description, path_for|
      context "with #{description}" do
        let(:page_path) { path_for.call(user) }
        let(:page_url) { "http://www.example.com#{page_path}" }

        before do
          get "/users/password/new", headers: { "Referer" => page_url }
          post "/users/password", params: { user: { email: user.email } }
        end

        it "does not edge cache the response that renders the flash", :aggregate_failures do
          expect(response).to redirect_to(page_url)
          follow_redirect!

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(reset_notice)
          expect(response.headers["Surrogate-Control"]).to be_nil
          expect(response.headers["X-Accel-Expires"]).to be_nil
          expect(response.headers["Cache-Control"]).not_to eq("public, no-cache")
        end

        it "consumes the flash so the next request is cacheable again", :aggregate_failures do
          follow_redirect!
          get page_path

          expect(response).to have_http_status(:ok)
          expect(response.body).not_to include(reset_notice)
          expect(response.headers["Surrogate-Control"]).to be_present
        end
      end
    end
  end

  describe "GET /:slug (organization page)" do
    let(:organization) { create(:organization) }
    let(:user) { create(:user) }

    before do
      create(:organization_membership, organization: organization, user: user, type_of_user: "member")
      create(:article, organization: organization, user: user, published: true)
    end

    context "when organization has no readme page" do
      it "renders the classic show template without showcase/all posts tabs", :aggregate_failures do
        get "/#{organization.slug}"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("sidebar-left")
        expect(response.body).not_to include("Organization Profile Navigation")
        expect(response.body).not_to include("Showcase")
        expect(response.body).not_to include("All Posts")
      end
    end

    context "when the organization has a pinned post" do
      let(:pinned_article) { create(:article, organization: organization, user: user, published: true) }

      before do
        create(:profile_pin, :for_organization, pinnable: pinned_article, profile: organization)
      end

      it "renders a dedicated pinned section without repeating the post and hides it if moved", :aggregate_failures do
        organization.update!(bg_color_hex: "#112233", text_color_hex: "#abcdef")

        # A rendered story card references its own "article-link-<id>" DOM id twice
        # (once as the id= attribute itself, once as an aria-labelledby reference to
        # it), so scanning for that bare string gives 2 per card. Match the id=
        # attribute specifically to count actual card instances.
        get "/#{organization.slug}"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(CGI.escapeHTML(pinned_article.title))
        expect(response.body).to include(I18n.t("views.users.pinned"))
        expect(response.body.scan(/id="article-link-#{pinned_article.id}"/).size).to eq(1)

        # The pinned label uses the organization's Brand color 1 / Brand color 2 pair,
        # not the community accent, so the two colors are always the org's own pairing
        label = Nokogiri::HTML(response.body).at_css("#substories .crayons-card > header > h3")
        expect(label.text).to include(I18n.t("views.users.pinned"))
        expect(label["style"]).to include("background-color: #112233")
        expect(label["style"]).to match(/(?<!-)color: #abcdef/)
        expect(label["class"]).not_to include("bg-accent-brand")
        expect(label["class"]).not_to include("color-base-inverted")

        # Falls back to the default text color when Brand color 2 is blank
        organization.update!(text_color_hex: nil)
        get "/#{organization.slug}"
        label = Nokogiri::HTML(response.body).at_css("#substories .crayons-card > header > h3")
        expect(label["style"]).to include("background-color: #112233")
        expect(label["style"]).to match(/(?<!-)color: #ffffff/)

        other_org = create(:organization)
        pinned_article.update_column(:organization_id, other_org.id)
        get "/#{organization.slug}"
        expect(response.body).not_to include(%(id="article-link-#{pinned_article.id}"))
      end
    end

    context "when organization has a readme page and org_readme flag is enabled" do
      let(:hidden_page) do
        create(:page, organization: organization, slug: "#{organization.slug}/talk", position: 2,
                      title: "Conference Talk", body_markdown: "**Hidden talk content**",
                      template: "full_within_layout", show_in_navigation: false)
      end

      before do
        create(:page, organization: organization, body_markdown: "**Welcome to our org!**",
                      title: "Showcase", description: "desc", slug: "#{organization.slug}-page",
                      template: "full_within_layout")
        FeatureFlag.add(:org_readme)
        FeatureFlag.enable(:org_readme, FeatureFlag::Actor[organization])
      end

      after { FeatureFlag.disable(:org_readme) }

      it "renders the readme show template by default and the classic feed when mode is all-posts",
         :aggregate_failures do
        get "/#{organization.slug}"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("<strong>Welcome to our org!</strong>")
        expect(response.body).not_to include("sidebar-left")
        expect(response.body).to include(
          "Organization Profile Navigation",
          "crayons-tabs__item crayons-tabs__item--current",
          "Showcase",
          "All Posts",
        )

        get "/#{organization.slug}", params: { mode: "all-posts" }
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("<strong>Welcome to our org!</strong>")
        expect(response.body).to include("sidebar-left", "Organization Profile Navigation", "Showcase", "All Posts")
      end

      it "uses the editable page title for the showcase tab and falls back when nil", :aggregate_failures do
        organization.main_page.update!(title: "✨ Showcase")

        get "/#{organization.slug}"
        showcase_tab = Nokogiri::HTML(response.body).at_css("#org-tab-nav a[href='/#{organization.slug}']")
        expect(showcase_tab.text.strip).to eq("✨ Showcase")
        expect(showcase_tab["data-text"]).to eq("✨ Showcase")

        get "/#{organization.slug}", params: { mode: "all-posts" }
        showcase_tab = Nokogiri::HTML(response.body).at_css("#org-tab-nav a[href='/#{organization.slug}']")
        expect(showcase_tab.text.strip).to eq("✨ Showcase")

        organization.main_page.update_column(:title, nil)

        get "/#{organization.slug}"
        showcase_tab = Nokogiri::HTML(response.body).at_css("#org-tab-nav a[href='/#{organization.slug}']")
        expect(showcase_tab.text.strip).to eq(I18n.t("views.organizations.showcase"))
        expect(showcase_tab["data-text"]).to eq(I18n.t("views.organizations.showcase"))
      end

      it "renders a custom page via clean and custom-domain permalinks and returns 404 when missing",
         :aggregate_failures do
        create(:page, organization: organization, body_markdown: "**Custom About Us**",
                      title: "About Us", description: "desc", slug: "#{organization.slug}/about",
                      template: "full_within_layout")
        get "/#{organization.slug}/p/about"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(
          "<strong>Custom About Us</strong>", "Organization Profile Navigation", "About Us"
        )

        expect do
          get "/#{organization.slug}/p/nonexistent"
        end.to raise_error(ActiveRecord::RecordNotFound)

        FeatureFlag.add(:org_custom_domain)
        FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor[organization])
        organization.update!(custom_domain: "custom.example.com")
        allow(Subforem).to receive(:cached_id_by_domain).with("custom.example.com").and_return(nil)

        ["/about", "/p/about", "/#{organization.slug}/p/about"].each do |path|
          get "http://custom.example.com#{path}"
          expect(response).to have_http_status(:ok)
          expect(response.body).to include("<strong>Custom About Us</strong>")
        end
      ensure
        FeatureFlag.disable(:org_custom_domain)
      end

      it "omits a hidden page's tab on the Showcase and All Posts views while keeping it public at its permalink",
         :aggregate_failures do
        hidden_page
        create(:page, organization: organization, slug: "#{organization.slug}/docs", position: 1)

        [nil, "all-posts"].each do |mode|
          get "/#{organization.slug}", params: { mode: mode }
          nav = Nokogiri::HTML(response.body).at_css("#org-tab-nav")
          expect(nav.at_css("a[href='/#{organization.slug}/p/talk']")).to be_nil
          expect(nav.at_css("a[href='/#{organization.slug}/p/docs']")).to be_present
          expect(nav.at_css(".org-tab-all-posts")["style"]).to include("margin-left: auto")
        end

        get "/#{organization.slug}/p/talk"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("<strong>Hidden talk content</strong>")
        nav = Nokogiri::HTML(response.body).at_css("#org-tab-nav")
        expect(nav.at_css("a[href='/#{organization.slug}/p/talk']")).to be_nil
        expect(nav.at_css("a[href='/#{organization.slug}/p/docs']")).to be_present
      end

      it "keeps a hidden page public at the custom-domain permalink without its tab", :aggregate_failures do
        hidden_page
        FeatureFlag.add(:org_custom_domain)
        FeatureFlag.enable(:org_custom_domain, FeatureFlag::Actor[organization])
        organization.update!(custom_domain: "custom.example.com")
        allow(Subforem).to receive(:cached_id_by_domain).with("custom.example.com").and_return(nil)

        get "http://custom.example.com/p/talk"

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("<strong>Hidden talk content</strong>")
        nav = Nokogiri::HTML(response.body).at_css("#org-tab-nav")
        expect(nav.at_css("a[href='/p/talk']")).to be_nil
        expect(nav.at_css("a[href='/']")).to be_present
      ensure
        FeatureFlag.disable(:org_custom_domain)
      end
    end

    context "when organization has a readme page but org_readme flag is disabled" do
      before do
        create(:page, organization: organization, body_markdown: "**Welcome to our org!**",
                      title: organization.name, description: "desc", slug: "#{organization.slug}-page",
                      template: "full_within_layout")
        FeatureFlag.add(:org_readme)
      end

      it "shows classic feed view without showcase/all posts tabs", :aggregate_failures do
        get "/#{organization.slug}"
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("sidebar-left")
        expect(response.body).not_to include("Organization Profile Navigation")
      end
    end
  end

  describe "InstantClick stylesheet fingerprinting and layout behavior" do
    it "renders data-style-fingerprint and outer shell link tags under normal navigation" do
      get "/"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("data-style-fingerprint=")
      expect(response.body).not_to include("expectedStyles")
      # Expect outer shell link tags
      expect(response.body).to include('id="main-minimal-stylesheet"')
    end

    it "renders internal navigation fragment without alignment script or outer shell links" do
      get "/", params: { i: "i" }
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("expectedStyles")
      expect(response.body).not_to include("pendingHref")
      # Internal navigation excludes the outer layout, so the outer shell links should not be rendered
      expect(response.body).not_to include('id="main-minimal-stylesheet"')
    end

    it "supports fingerprinted internal navigation params" do
      get "/", params: { i: "cc9ed033eb" }
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("expectedStyles")
      expect(response.body).not_to include('id="main-minimal-stylesheet"')
    end
  end

  describe "GET /:username top-level entity lookup short-circuiting" do
    it "skips podcast, organization, and top-level page slug queries when a user matches", :aggregate_failures do
      user = create(:user)
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get "/#{user.username}"
      end

      expect(response).to have_http_status(:ok)
      expect(queries.grep(/FROM "podcasts"/)).to be_empty
      expect(queries.grep(/FROM "organizations" WHERE "organizations"\."slug"/)).to be_empty
      expect(queries.grep(/FROM "pages" WHERE "pages"\."slug"/)).to be_empty
    end

    it "skips top-level page and podcast slug queries when an organization matches", :aggregate_failures do
      organization = create(:organization)
      user = create(:user)
      create(:organization_membership, organization: organization, user: user, type_of_user: "member")
      create(:article, organization: organization, user: user, published: true)
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get "/#{organization.slug}"
      end

      expect(response).to have_http_status(:ok)
      expect(queries.grep(/FROM "podcasts"/)).to be_empty
      expect(queries.grep(/FROM "pages" WHERE "pages"\."slug" = '#{organization.slug}'/)).to be_empty
    end

    it "skips article, profile pin, and followed tag queries when articles_count and following_tags_count are zero",
       :aggregate_failures do
      user = create(:user)
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get "/#{user.username}"
      end

      expect(response).to have_http_status(:ok)
      expect(queries.grep(/FROM "articles"/)).to be_empty
      expect(queries.grep(/FROM "profile_pins"/)).to be_empty
      expect(queries.grep(/FROM "tags" INNER JOIN "follows"/)).to be_empty
    end

    it "queries member organizations only once when rendering the profile sidebar", :aggregate_failures do
      organization = create(:organization)
      user = create(:user)
      create(:organization_membership, organization: organization, user: user, type_of_user: "member")
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get "/#{user.username}"
      end

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(CGI.escapeHTML(organization.name))
      expect(queries.grep(/FROM "organization_memberships" WHERE "organization_memberships"\."user_id"/))
        .to be_empty
      expect(queries.grep(/FROM "organizations" INNER JOIN "organization_memberships"/))
        .to have_attributes(size: 1)
    end

    it "skips JSON-LD generation for internal navigation and signed-in profile requests", :aggregate_failures do
      user = create(:user)

      get "/#{user.username}"
      expect(response.body).to include('type="application/ld+json"')

      get "/#{user.username}", params: { i: "i" }
      expect(response.body).not_to include('type="application/ld+json"')

      sign_in user
      get "/#{user.username}"
      expect(response.body).not_to include('type="application/ld+json"')
    end
  end

  describe "GET / home feed context note and organization preloading" do
    let(:user) { create(:user) }

    it "preloads context notes in one query across featured, pinned, and feed stories", :aggregate_failures do
      stories = create_list(:article, 3, user: user, published: true, score: 10, hotness_score: 100)
      pinned = create(:article, user: user, published: true, score: 10, hotness_score: 50)
      PinnedArticle.set(pinned)
      create(:context_note, article: stories.first, content: "first home note")
      create(:context_note, article: stories.first, content: "second home note")
      create(:context_note, article: pinned, content: "pinned home note")

      context_note_queries = 0
      callback = lambda do |*, payload|
        context_note_queries += 1 if payload[:sql].include?('FROM "context_notes"')
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get "/" }

      expect(response).to have_http_status(:ok)
      expect(context_note_queries).to eq(1)
      expect(response.body).to include("first home note", "pinned home note")
      expect(response.body).not_to include("second home note")
    ensure
      PinnedArticle.remove
    end

    it "preloads context notes in a single query on latest and timeframe feeds", :aggregate_failures do
      article = create(:article, user: user, published: true, score: 25, hotness_score: 100)
      create(:context_note, article: article, content: "first timeframe note")
      create(:context_note, article: article, content: "second timeframe note")

      ["/latest", "/top/week"].each do |path|
        context_note_queries = 0
        callback = lambda do |*, payload|
          context_note_queries += 1 if payload[:sql].include?('FROM "context_notes"')
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get path }

        expect(response).to have_http_status(:ok)
        expect(context_note_queries).to eq(1)
        expect(response.body).to include("first timeframe note")
        expect(response.body).not_to include("second timeframe note")
      end
    end

    it "batches organization lookups for signed-out home feed renders", :aggregate_failures do
      org = create(:organization)
      count_org_queries = lambda do
        org_queries = 0
        callback = lambda do |*, payload|
          org_queries += 1 if payload[:sql].include?('FROM "organizations"')
        end
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get "/" }
        org_queries
      end

      create(:article, user: user, organization: org, published: true, score: 10, hotness_score: 100)
      count_org_queries.call
      baseline = count_org_queries.call
      expect(response).to have_http_status(:ok)

      create_list(:article, 2, user: user, organization: org, published: true, score: 10, hotness_score: 90)
      2.times do
        create(:article, user: user, organization: create(:organization),
                         published: true, score: 10, hotness_score: 80)
      end

      expect(count_org_queries.call).to be <= baseline
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(CGI.escapeHTML(org.name))
    end
  end

  describe "signed-out homepage elevated events sidebar" do
    after do
      FeatureFlag.remove(Events::UpcomingSidebarEvents::FEATURE_FLAG)
    end

    it "omits the events sidebar and keeps #sticky-billboard sticky unless the flag is enabled globally",
       :aggregate_failures do
      create(
        :event,
        title: "Hidden Signed-Out Event",
        elevated: true,
        published: true,
        start_time: 1.hour.from_now,
        end_time: 2.hours.from_now,
      )
      create(:billboard, published: true, approved: true, placement_area: "sidebar_right_third")

      allow(Events::UpcomingSidebarEvents).to receive(:call).and_call_original
      get "/"

      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("#upcoming-events")).to be_nil
      expect(doc.at_css("#sticky-billboard")["class"].to_s.split).to include("sidebar-sticky-element")
      expect(Events::UpcomingSidebarEvents).not_to have_received(:call)

      FeatureFlag.enable(Events::UpcomingSidebarEvents::FEATURE_FLAG, user)
      get "/"

      expect(response.body).not_to include("Hidden Signed-Out Event")
      expect(Events::UpcomingSidebarEvents).not_to have_received(:call)
    end

    it "renders elevated events last and sticky for signed-out visitors when enabled globally",
       :aggregate_failures do
      FeatureFlag.enable(Events::UpcomingSidebarEvents::FEATURE_FLAG)
      create(:tag, name: "rubymagoo")
      allow(Settings::General).to receive(:sidebar_tags).and_return(["rubymagoo"])
      create(:billboard, published: true, approved: true, placement_area: "sidebar_right_third")
      create(
        :event,
        title: "Priority Signed-Out Challenge",
        type_of: "challenge",
        priority_elevation: true,
        published: true,
        start_time: 2.days.from_now,
        end_time: 4.days.from_now,
      )
      create(
        :event,
        title: "Signed-Out Live Stream",
        type_of: "live_stream",
        elevated: true,
        published: true,
        primary_stream_url: "https://www.youtube.com/watch?v=signedoutlv",
        start_time: 15.minutes.ago,
        end_time: 45.minutes.from_now,
      )
      4.times do |i|
        create(
          :event,
          title: "Extra Signed-Out Event #{i + 1}",
          elevated: true,
          published: true,
          start_time: (i + 5).days.from_now,
          end_time: (i + 6).days.from_now,
        )
      end

      get "/"

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      aside = doc.at_css("aside#sidebar-additional")
      expect(aside).to be_present
      expect(aside.element_children.last["id"]).to eq("upcoming-events")
      expect(aside.element_children.last["class"].to_s.split).to include("sidebar-sticky-element")

      sticky_billboard = doc.at_css("#sticky-billboard")
      expect(sticky_billboard).to be_present
      expect(sticky_billboard["class"].to_s.split).not_to include("sidebar-sticky-element")

      titles = doc.css("#upcoming-events .sidebar-event-item__title").map { |node| node.text.strip }
      expect(titles.size).to eq(5)
      expect(titles.first(2)).to eq(["Signed-Out Live Stream", "Priority Signed-Out Challenge"])
      expect(doc.css("#upcoming-events iframe.sidebar-event-item__iframe").size).to eq(1)
      expect(doc.at_css("#upcoming-events .sidebar-events-card__more-link")["href"]).to eq("/events")
    end

    it "skips loading sidebar events on signed-in homepage HTML since the sidebar loads asynchronously" do
      FeatureFlag.enable(Events::UpcomingSidebarEvents::FEATURE_FLAG)
      create(
        :event,
        title: "Async Signed-In Event",
        elevated: true,
        published: true,
        start_time: 1.hour.from_now,
        end_time: 2.hours.from_now,
      )
      allow(Events::UpcomingSidebarEvents).to receive(:call).and_call_original

      sign_in user
      get "/"

      expect(response).to have_http_status(:ok)
      expect(Events::UpcomingSidebarEvents).not_to have_received(:call)
      expect(response.body).not_to include("Async Signed-In Event")
    end
  end
end
