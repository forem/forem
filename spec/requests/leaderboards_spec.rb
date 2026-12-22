require "rails_helper"

RSpec.describe "Leaderboards" do
  describe "GET /leaderboard" do
    let!(:user_high) { create_leaderboard_user(name: "Alice", username: "alice", badge_achievements_count: 5) }
    let!(:user_low) { create_leaderboard_user(name: "Bob", username: "bob", badge_achievements_count: 2) }

    before do
      allow(Settings::General).to receive(:mascot_user_id).and_return(nil)
      allow(Settings::Community).to receive(:staff_user_id).and_return(nil)
    end

    def create_leaderboard_user(*traits, **attrs)
      create(:user, :without_profile, *traits, profile_image: nil, **attrs)
    end

    it "renders the leaderboard with 1-minute edge cache headers and descending badge order", :aggregate_failures do
      get "/leaderboard"

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("public, no-cache")
      expect(response.headers["Surrogate-Control"]).to include("max-age=60")
      expect(response.body.index(user_high.name)).to be < response.body.index(user_low.name)
    end

    it "displays the user's recent badges with lazy-loaded badge images", :aggregate_failures do
      badge = create(:badge, title: "Super Author", slug: "super-author")
      create(:badge_achievement, user: user_high, badge: badge)

      get "/leaderboard"
      expect(response.body).to include("Super Author")
      expect(response.body).to include(CGI.escapeHTML(badge.badge_image_url))
      expect(response.parsed_body.at_css(".recent-badge-img")["loading"]).to eq("lazy")
    end

    it "displays only registered, non-suspended, non-spam users", :aggregate_failures do
      create_leaderboard_user(:suspended, name: "Charlie", username: "charlie", badge_achievements_count: 10)
      create_leaderboard_user(:spam, name: "David", username: "david", badge_achievements_count: 12)

      get "/leaderboard"

      # Alice and Bob should be displayed
      expect(response.body).to include("Alice")
      expect(response.body).to include("@alice")
      expect(response.body).to include("5")

      expect(response.body).to include("Bob")
      expect(response.body).to include("@bob")
      expect(response.body).to include("2")

      # Charlie and David should NOT be displayed as they are suspended/spam
      expect(response.body).not_to include("Charlie")
      expect(response.body).not_to include("@charlie")

      expect(response.body).not_to include("David")
      expect(response.body).not_to include("@david")
    end

    it "excludes users with 0 badge achievements", :aggregate_failures do
      create_leaderboard_user(name: "ZeroBadgeUser", username: "zerobadge", badge_achievements_count: 0)

      get "/leaderboard"
      expect(response.body).not_to include("ZeroBadgeUser")
      expect(response.body).not_to include("@zerobadge")
    end

    it "excludes mascot and staff accounts", :aggregate_failures do
      mascot = create_leaderboard_user(name: "MascotUser", username: "mascot_user", badge_achievements_count: 8)
      staff = create_leaderboard_user(name: "StaffUser", username: "staff_user", badge_achievements_count: 7)

      allow(Settings::General).to receive(:mascot_user_id).and_return(mascot.id)
      allow(Settings::Community).to receive(:staff_user_id).and_return(staff.id)

      get "/leaderboard"

      expect(response.body).not_to include("MascotUser")
      expect(response.body).not_to include("@mascot_user")
      expect(response.body).not_to include("StaffUser")
      expect(response.body).not_to include("@staff_user")
    end

    it "limits the results to 100 users" do
      now = Time.current
      User.insert_all(
        Array.new(105) do |i|
          {
            name: "Leaderboard User #{i}",
            username: "leaderboard_user_#{i}",
            email: "leaderboard_#{i}@example.com",
            registered: true,
            badge_achievements_count: 1,
            created_at: now,
            updated_at: now
          }
        end,
      )

      get "/leaderboard"
      # There should be exactly 100 rows rendered
      row_count = response.body.scan("leaderboard-row").length
      expect(row_count).to eq(100)
    end

    context "with fragment caching enabled" do
      around do |example|
        original_cache_store = ActionController::Base.cache_store
        original_perform_caching = ActionController::Base.perform_caching

        ActionController::Base.cache_store = ActiveSupport::Cache::MemoryStore.new
        ActionController::Base.perform_caching = true

        example.run
      ensure
        ActionController::Base.perform_caching = original_perform_caching
        ActionController::Base.cache_store = original_cache_store
      end

      it "busts the cache and displays updated user name" do
        get "/leaderboard"
        expect(response.body).to include("Alice")

        user_high.update!(name: "Alice Modified", profile_updated_at: Time.current)

        get "/leaderboard"
        expect(response.body).to include("Alice Modified")
        expect(response.body).not_to include(">Alice</a>")
      end

      it "busts the cache and displays updated badge counts when a new badge is achieved", :aggregate_failures do
        get "/leaderboard"
        expect(response.body).to include("Alice", "5", "--row-percentage: 40%;")

        badge = create(:badge, title: "Super Author", slug: "super-author")
        create(:badge_achievement, user: user_high, badge: badge)
        user_high.reload

        get "/leaderboard"
        expect(response.body).to include("Super Author", "6", "--row-percentage: 33%;")
      end

      it "does not leak Following indicators or percentages into the shared global row cache", :aggregate_failures do
        viewer = create_leaderboard_user(name: "Viewer", username: "viewer", badge_achievements_count: 3)
        sign_in viewer
        Follow.create!(follower: viewer, followable: user_low)

        get leaderboard_path(filter: "following")
        expect(response.parsed_body.at_css(".leaderboard-page .c-indicator")&.text).to eq("You")
        expect(response.body).to include("--row-percentage: 100%;")

        sign_out viewer
        get leaderboard_path
        expect(response.parsed_body.css(".leaderboard-page .c-indicator")).to be_empty
        expect(response.body).to include("--row-percentage: 60%;")
      end

      it "does not reuse a Following row marked You when the viewer ranks first in both views", :aggregate_failures do
        leader = create_leaderboard_user(name: "Leader", username: "leader_u", badge_achievements_count: 6)
        Follow.create!(follower: leader, followable: user_low)
        sign_in leader

        get leaderboard_path(filter: "following")
        expect(response.parsed_body.at_css(".leaderboard-page .c-indicator")&.text).to eq("You")

        sign_out leader
        get leaderboard_path
        expect(response.parsed_body.css(".leaderboard-row").first.text).to include("Leader")
        expect(response.parsed_body.css(".leaderboard-page .c-indicator")).to be_empty

        sign_in leader
        get leaderboard_path(filter: "following")
        expect(response.parsed_body.at_css(".leaderboard-page .c-indicator")&.text).to eq("You")
      end
    end

    context "with the Following filter" do
      let(:viewer) { create_leaderboard_user(name: "Viewer", username: "viewer", badge_achievements_count: 3) }

      def leaderboard_page
        response.parsed_body.at_css(".leaderboard-page")
      end

      it "falls back to the cached public leaderboard when signed out", :aggregate_failures do
        get leaderboard_path(filter: "following")

        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to eq("public, no-cache")
        expect(response.headers["Surrogate-Control"]).to include("max-age=60")
        expect(leaderboard_page.css("nav.crayons-tabs")).to be_empty
        expect(leaderboard_page.text).to include("Alice", "Bob")
        expect(leaderboard_page.at_css("a[href='#{badges_path}']")).to be_present
      end

      it "renders Following leaderboard with private no-store caching and You badge", :aggregate_failures do
        blocked = create_leaderboard_user(name: "Blocked", username: "blocked_u", badge_achievements_count: 9)
        user_blocked = create_leaderboard_user(name: "UserBlocked", username: "ublocked", badge_achievements_count: 9)
        suspended = create_leaderboard_user(:suspended, name: "Susp", username: "susp_u", badge_achievements_count: 9)
        zero = create_leaderboard_user(name: "NoBadges", username: "no_badges", badge_achievements_count: 0)
        badge = create(:badge, title: "Viewer Badge", slug: "viewer-badge")
        create(:badge_achievement, user: viewer, badge: badge)
        Follow.create!(follower: viewer, followable: user_low)
        Follow.create!(follower: viewer, followable: blocked, blocked: true)
        UserBlock.create!(blocker: viewer, blocked: user_blocked)
        Follow.create!(follower: viewer, followable: user_blocked)
        Follow.create!(follower: viewer, followable: suspended)
        Follow.create!(follower: viewer, followable: zero)
        sign_in viewer

        get leaderboard_path(filter: "following")

        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to eq("private, no-store")
        expect(response.headers["Surrogate-Control"]).to eq("no-store")
        expect(leaderboard_page.at_css("nav.crayons-tabs [aria-current=page]")["href"])
          .to eq(leaderboard_path(filter: "following"))
        expect(leaderboard_page.css(".leaderboard-row").size).to eq(2)
        expect(response.body.index("Viewer")).to be < response.body.index("Bob")
        expect(leaderboard_page.text).not_to include("Alice", "Blocked", "UserBlocked", "Susp", "NoBadges")
        expect(leaderboard_page.at_css(".c-indicator").text).to eq(I18n.t("views.leaderboards.index.you"))
        expect(leaderboard_page.at_css(".recent-badge-img")["alt"]).to eq("Viewer Badge")
        expect(leaderboard_page.at_css(".recent-badge-img")["loading"]).to eq("lazy")
        expect(leaderboard_page.css(".leaderboard-row").first["style"]).to include("--row-percentage: 100%;")
        expect(leaderboard_page.css(".leaderboard-row").last["style"]).to include("--row-percentage: 50%;")
      end

      it "shows tabs on Everyone and falls back cleanly for unknown filter values", :aggregate_failures do
        sign_in viewer

        get leaderboard_path(filter: "unknown")

        expect(response).to have_http_status(:ok)
        expect(leaderboard_page.css("nav.crayons-tabs a").pluck("href"))
          .to eq([leaderboard_path, leaderboard_path(filter: "following")])
        expect(leaderboard_page.at_css("nav.crayons-tabs [aria-current=page]")["href"]).to eq(leaderboard_path)
        expect(leaderboard_page.text).to include("Alice", "Bob")
      end

      it "shows standing prompts for zero-badge and solo-ranked viewers", :aggregate_failures do
        starter = create_leaderboard_user(name: "Starter", username: "starter", badge_achievements_count: 0)
        Follow.create!(follower: starter, followable: user_low)
        sign_in starter

        get leaderboard_path(filter: "following")
        expect(leaderboard_page.css(".leaderboard-row").size).to eq(1)
        expect(leaderboard_page.text).to include("Bob", I18n.t("views.leaderboards.index.earn_first_badge"))
        expect(leaderboard_page.at_css(".border-0.border-t-1.border-solid.border-base-10")).to be_present
        expect(leaderboard_page.css("a[href='#{badges_path}']").size).to be >= 2

        sign_in viewer
        get leaderboard_path(filter: "following")
        expect(leaderboard_page.css(".leaderboard-row").size).to eq(1)
        expect(leaderboard_page.text).to include("Viewer", I18n.t("views.leaderboards.index.only_you"))
        expect(leaderboard_page.at_css("a[href='#{leaderboard_path}']")).to be_present
      end

      it "renders a helpful empty state with recovery links when nobody in Following has badges", :aggregate_failures do
        empty_user = create_leaderboard_user(name: "Empty", username: "empty_u", badge_achievements_count: 0)
        sign_in empty_user

        get leaderboard_path(filter: "following")

        expect(response).to have_http_status(:ok)
        expect(leaderboard_page.css(".leaderboard-row")).to be_empty
        expect(leaderboard_page.text).to include(I18n.t("views.leaderboards.index.no_following_users"))
        expect(leaderboard_page.css("a[href='#{leaderboard_path}']")).not_to be_empty
        expect(leaderboard_page.css("a[href='#{badges_path}']")).not_to be_empty
      end

      %w[fr pt].each do |locale|
        it "preserves #{locale} locale across tabs, badges CTA, and recovery links", :aggregate_failures do
          local_user = create_leaderboard_user(name: "Local", username: "local_#{locale}", badge_achievements_count: 0)
          sign_in local_user
          localized_board = "/locale/#{locale}/leaderboard"
          localized_badges = "/locale/#{locale}/badges"

          get localized_board
          expect(leaderboard_page.css("nav.crayons-tabs a").pluck("href"))
            .to eq([localized_board, "#{localized_board}?filter=following"])
          expect(leaderboard_page.at_css("a[href='#{localized_badges}']")).to be_present

          get "#{localized_board}?filter=following"
          empty_copy = I18n.t("views.leaderboards.index.no_following_users", locale: locale)
          expect(leaderboard_page.text).to include(empty_copy)
          expect(leaderboard_page.css("a[href='#{localized_board}']")).not_to be_empty
          expect(leaderboard_page.css("a[href='#{localized_badges}']")).not_to be_empty
        end
      end
    end
  end
end
