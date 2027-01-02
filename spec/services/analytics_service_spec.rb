require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AnalyticsService, type: :service do
  before_all { RequestStore.clear! }

  # Group setup precedes the per-example subforem reset and clock freeze.
  # Re-fetch shared records after each rollback to discard cached associations.
  let_it_be(:user, refind: true) { with_analytics_time { create(:user, :without_profile, profile_image: nil) } }
  let_it_be(:second_user, refind: true) { with_analytics_time { create(:user, :without_profile, profile_image: nil) } }
  let_it_be(:third_user, refind: true) { with_analytics_time { create(:user, :without_profile, profile_image: nil) } }
  let_it_be(:fourth_user, refind: true) { with_analytics_time { create(:user, :without_profile, profile_image: nil) } }
  let_it_be(:organization, refind: true) { with_analytics_time { create(:organization) } }

  let(:article) { insert_article(user: user) }

  shared_context "with a published analytics article" do
    let_it_be(:article, refind: true) do
      RequestStore.clear!
      with_analytics_time { insert_article(user: user) }
    end
  end

  def insert_row(model, **row)
    model.find(model.insert_all!([row], returning: %i[id]).rows.first.first)
  end

  def insert_article(user:, organization: nil, published: true, published_at: Time.current, **attrs)
    now = Time.current
    slug = "analytics-#{SecureRandom.hex(6)}"
    insert_row(Article, user_id: user.id, organization_id: organization&.id,
                        subforem_id: RequestStore.store[:subforem_id], published: published,
                        published_at: published_at, title: "Analytics Post", slug: slug,
                        path: "/#{user.username}/#{slug}", body_markdown: "Body",
                        created_at: now, updated_at: now, **attrs)
  end

  def insert_comment(article:, author: user, score: 1, created_at: Time.current)
    insert_row(Comment, commentable_id: article.id, commentable_type: "Article", user_id: author.id,
                        score: score, body_markdown: "Comment #{SecureRandom.hex(6)}",
                        created_at: created_at, updated_at: created_at)
  end

  def insert_follow(followable:, follower: second_user, blocked: false, created_at: Time.current)
    insert_row(Follow, followable_id: followable.id, followable_type: followable.class.name,
                       follower_id: follower.id, follower_type: follower.class.name,
                       blocked: blocked, created_at: created_at, updated_at: created_at)
  end

  def insert_reactions(article, *categories, reactor: user, created_at: Time.current)
    rows = categories.map do |cat|
      { reactable_id: article.id, reactable_type: "Article", user_id: reactor&.id,
        category: cat.to_s, status: "valid", created_at: created_at, updated_at: created_at }
    end
    Reaction.insert_all!(rows, returning: %i[id]).rows.first.first
  end

  def with_analytics_time(&block)
    # PostgreSQL buckets dates in UTC. Keep the owner's registration floor
    # and the examples on the same day even when Zonebie picks UTC+13.
    Timecop.freeze("2019-04-01T12:00:00Z") do
      Time.use_zone("UTC", &block)
    end
  end

  around { |example| with_analytics_time { example.run } }

  def add_membership(org, member, role)
    # The membership factory disables the model's after_create callback globally.
    org.organization_memberships.create!(user: member, type_of_user: role)
  end

  def format_date(datetime)
    # PostgreSQL DATE(..) function uses UTC.
    datetime.utc.to_date.iso8601
  end

  describe "initialization" do
    it "raises an error if start date or end date is invalid", :aggregate_failures do
      stubbed_user = build_stubbed(:user)
      expect { described_class.new(stubbed_user, start_date: "2000-") }.to raise_error(ArgumentError)
      expect { described_class.new(stubbed_user, end_date: "2000-") }.to raise_error(ArgumentError)
    end

    it "raises an error if an article does not belong to the user" do
      article = insert_article(user: second_user)
      expect { described_class.new(user, article_id: article.id) }.to raise_error(ArgumentError)
    end

    it "clamps start_date to the owner's registration date when an earlier date is requested" do
      late_user = build_stubbed(:user, registered_at: Time.zone.parse("2020-06-01"))
      service = described_class.new(late_user, start_date: "2015-01-01", end_date: "2020-06-30")
      # Weekly bucketing kicks in here (range > 180 days), so the first bucket
      # is the Monday of the week containing the registration date, not 2015.
      expect(service.grouped_by_day.keys.first).to eq("2020-06-01")
    end

    it "leaves start_date unchanged when it is after the owner's registration" do
      early_user = build_stubbed(:user, registered_at: Time.zone.parse("2018-01-01"))
      service = described_class.new(early_user, start_date: "2019-04-01", end_date: "2019-04-04")
      expect(service.grouped_by_day.keys.first).to eq("2019-04-01")
    end

    it "clamps to the article's published_at when article_id is set, ignoring the owner's registration" do
      # Real-world case: an article is cross-posted into an organization that
      # was created long after the article was published. The org-creation
      # floor would silently chop off every bit of activity from before the
      # org existed; the article's stats should reflect the article's own
      # lifetime instead. (Time is frozen at 2019-04-01 by the outer before
      # block, so we use dates relative to that anchor.)
      org = organization
      org.update_columns(created_at: Time.zone.parse("2019-03-27"))
      add_membership(org, second_user, "admin")
      article = insert_article(user: second_user, organization: org, published_at: Time.zone.parse("2018-05-01"))

      service = described_class.new(
        org,
        start_date: "2010-04-01",
        end_date: "2019-04-01",
        article_id: article.id,
      )

      # Floor is the article's published_at (2018-05-01), NOT the org's
      # created_at (2019-03-27). Range > 180 days so weekly bucketing snaps
      # the first bucket to the Monday of the publish week (2018-04-30).
      expect(service.grouped_by_day.keys.first).to eq("2018-04-30")
    end
  end

  describe "adaptive bucketing" do
    it "uses daily buckets when the range is within DAILY_HISTORY_DAYS" do
      stubbed_user = build_stubbed(:user, registered_at: Time.current)
      service = described_class.new(stubbed_user, start_date: "2019-04-01", end_date: "2019-04-04")
      expect(service.grouped_by_day.keys).to eq(%w[2019-04-01 2019-04-02 2019-04-03 2019-04-04])
    end

    it "uses weekly buckets for old data and daily buckets for the most recent DAILY_HISTORY_DAYS" do
      long_user = build_stubbed(:user, registered_at: Time.zone.parse("2018-01-01"))
      Timecop.freeze("2020-04-01T12:00:00Z") do
        service = described_class.new(long_user, start_date: "2019-04-01", end_date: "2020-04-01")
        keys = service.grouped_by_day.keys
        # Older portion: weekly Mondays. Recent 180 days: daily.
        expect(keys.first).to eq("2019-04-01") # a Monday
        expect(keys).to include("2020-03-31") # daily bucket near the end
        # Buckets in the older portion should be 7 days apart.
        weekly_keys = keys.select { |k| Date.parse(k) < (Date.parse("2020-04-01") - 180) }
        gaps = weekly_keys.each_cons(2).map { |a, b| (Date.parse(b) - Date.parse(a)).to_i }
        expect(gaps).to all(eq(7))
      end
    end
  end

  describe "#totals" do
    let(:analytics_service) { described_class.new(user) }

    it "returns the stats structure and zero totals when there is no activity", :aggregate_failures do
      totals = analytics_service.totals
      expect(totals.keys.to_set).to eq(%i[comments reactions follows page_views].to_set)
      expect(totals[:comments].keys).to eq(%i[total])
      expect(totals[:comments]).to eq(total: 0)
      expect(totals[:follows].keys).to eq(%i[total])
      expect(totals[:follows]).to eq(total: 0)
      expect(totals[:page_views].keys).to eq(%i[total average_read_time_in_seconds total_read_time_in_seconds])
      expect(totals[:page_views]).to eq(total: 0, average_read_time_in_seconds: 0, total_read_time_in_seconds: 0)
    end

    it "returns totals stats for an org" do
      totals = described_class.new(organization).totals
      expect(totals.keys.to_set).to eq(%i[comments reactions follows page_views].to_set)
    end

    describe "comments stats" do
      include_context "with a published analytics article"

      it "returns the total number of comments" do
        insert_comment(article: article, author: user, score: 1)
        expected_stats = { total: 1 }
        expect(analytics_service.totals[:comments]).to eq(expected_stats)
      end

      it "returns zero as total if there are no scored comments" do
        insert_comment(article: article, author: user, score: 0)
        expected_stats = { total: 0 }
        expect(analytics_service.totals[:comments]).to eq(expected_stats)
      end
    end

    describe "reactions stats" do
      include_context "with a published analytics article"

      before { Reaction.where(reactable: article).delete_all }

      it "returns zeroed stats when there are no public category reactions", :aggregate_failures do
        expect(described_class.new(user).totals[:reactions]).to eq(
          total: 0, like: 0, readinglist: 0, unicorn: 0,
          exploding_head: 0, raised_hands: 0, fire: 0, gem: 0, unique_reactors: 0
        )
        insert_reactions(article, :thumbsdown)
        expect(analytics_service.totals[:reactions][:total]).to eq(0)
      end

      it "returns the number of reactions by category and zeroes for absent categories", :aggregate_failures do
        create(:reaction, reactable: article, category: :like, user: user)
        expect(described_class.new(user).totals[:reactions]).to eq(
          total: 1, like: 1, readinglist: 0, unicorn: 0,
          exploding_head: 0, raised_hands: 0, fire: 0, gem: 0, unique_reactors: 1
        )

        Reaction.where(reactable: article).delete_all
        create(:reaction, reactable: article, category: :unicorn, user: user)
        expect(described_class.new(user).totals[:reactions]).to include(total: 1, like: 0, readinglist: 0, unicorn: 1)

        insert_reactions(article, :readinglist, :exploding_head, :raised_hands, :fire)
        expect(analytics_service.totals[:reactions]).to eq(
          total: 5, like: 0, readinglist: 1, unicorn: 1,
          exploding_head: 1, raised_hands: 1, fire: 1, gem: 0, unique_reactors: 1
        )
      end

      it "includes gems in total and deduplicates gem givers in unique_reactors", :aggregate_failures do
        curator = second_user
        article.update_columns(favorited_by_user_id: curator.id, favorited_at: Time.current)
        create(:reaction, reactable: article, category: :like, user: curator)

        expect(described_class.new(user).totals[:reactions]).to include(
          total: 2, like: 1, gem: 1, unique_reactors: 1,
        )

        ArticleActivity.find_or_create_by!(article_id: article.id).recompute_all!
        expect(described_class.new(user).totals[:reactions]).to include(
          total: 2, like: 1, gem: 1, unique_reactors: 1,
        )
      end

      it "returns the number of unique reactors" do
        insert_reactions(article, :like, :unicorn)
        insert_reactions(article, :like, reactor: second_user)
        expect(analytics_service.totals[:reactions][:unique_reactors]).to eq(2)
      end
    end

    describe "follows stats" do
      it "returns the total number of follows" do
        insert_follow(followable: user)
        expected_stats = { total: 1 }
        expect(analytics_service.totals[:follows]).to eq(expected_stats)
      end
    end

    describe "page views stats" do
      include_context "with a published analytics article"

      it "returns the total number of page views from ArticleActivity" do
        create(:page_view, user: user, article: article, counts_for_number_of_views: 1)
        ArticleActivity.find_or_create_by!(article_id: article.id).recompute_all!
        expect(analytics_service.totals[:page_views][:total]).to eq(1)
      end

      it "returns the average read time in seconds" do
        create(:page_view, user: user, article: article, time_tracked_in_seconds: 15)
        create(:page_view, user: user, article: article, time_tracked_in_seconds: 45)
        expect(analytics_service.totals[:page_views][:average_read_time_in_seconds]).to eq(30)
      end

      it "returns the total read time in seconds" do
        create(:page_view, user: user, article: article, time_tracked_in_seconds: 15, counts_for_number_of_views: 1)
        create(:page_view, user: user, article: article, time_tracked_in_seconds: 45, counts_for_number_of_views: 1)
        ArticleActivity.find_or_create_by!(article_id: article.id).recompute_all!
        # average read time * total_views = 30 * 2 = 60
        expect(analytics_service.totals[:page_views][:total_read_time_in_seconds]).to eq(60)
      end
    end
  end

  describe "activity cache lookup" do
    it "uses an existing activity for a string article ID without enqueueing a backfill" do
      ArticleActivity.create!(article: article, total_page_views: 42,
                              daily_page_views: { "2019-04-01" => { "total" => 42 } })
      allow(Articles::BackfillActivitiesWorker).to receive(:perform_async)

      service = described_class.new(user, article_id: article.id.to_s)

      expect(service.totals[:page_views][:total]).to eq(42)
      expect(Articles::BackfillActivitiesWorker).not_to have_received(:perform_async)
    end

    it "enqueues missing article IDs in canonical order" do
      articles = Array.new(2) { insert_article(user: user) }
      allow(Articles::BackfillActivitiesWorker).to receive(:perform_async)

      described_class.new(user).totals

      expect(Articles::BackfillActivitiesWorker).to have_received(:perform_async).with(articles.map(&:id).sort)
    end
  end

  describe "#grouped_by_day" do
    it "returns the daily stats structure and zero totals when there is no activity", :aggregate_failures do
      stats = described_class.new(
        user, start_date: "2019-04-01", end_date: "2019-04-04"
      ).grouped_by_day
      expect(stats.keys).to eq(%w[2019-04-01 2019-04-02 2019-04-03 2019-04-04])
      stats.each_value do |day|
        expect(day.keys.to_set).to eq(%i[comments reactions page_views follows].to_set)
        expect(day[:comments].keys).to eq(%i[total])
        expect(day[:comments]).to eq(total: 0)
        expect(day[:follows].keys).to eq(%i[total])
        expect(day[:follows]).to eq(total: 0)
      end

      stats = described_class.new(user, start_date: "2019-04-01").grouped_by_day
      expect(stats["2019-04-01"].keys.to_set).to eq(%i[comments reactions page_views follows].to_set)
      expect(stats["2019-04-01"][:follows].keys).to eq(%i[total])
      expect(stats["2019-04-01"][:follows]).to eq(total: 0)
    end

    it "returns stats for an org" do
      stats = described_class.new(
        organization, start_date: "2019-04-01", end_date: "2019-04-04"
      ).grouped_by_day
      expect(stats.keys).to eq(%w[2019-04-01 2019-04-02 2019-04-03 2019-04-04])
      expect(stats["2019-04-01"].keys.to_set).to eq(%i[comments reactions page_views follows].to_set)
    end

    describe "comments stats on a specific day" do
      include_context "with a published analytics article"

      it "returns the total number of comments" do
        comment = insert_comment(article: article, author: user, score: 1)
        expected_stats = { total: 1 }
        date = format_date(comment.created_at)
        analytics_service = described_class.new(user, start_date: date)
        expect(analytics_service.grouped_by_day[date][:comments]).to eq(expected_stats)
      end

      it "returns zero as total if there are no scored comments" do
        comment = insert_comment(article: article, author: user, score: 0)
        expected_stats = { total: 0 }
        date = format_date(comment.created_at)
        analytics_service = described_class.new(user, start_date: date)
        expect(analytics_service.grouped_by_day[date][:comments]).to eq(expected_stats)
      end
    end

    describe "reactions stats on a specific day" do
      include_context "with a published analytics article"

      before { Reaction.where(reactable: article).delete_all }

      it "returns zeroed stats when there are no public category reactions", :aggregate_failures do
        stats = described_class.new(user, start_date: "2019-04-01").grouped_by_day["2019-04-01"][:reactions]
        expect(stats.keys).to eq(
          %i[total like readinglist unicorn exploding_head raised_hands fire gem unique_reactors],
        )
        reaction = create(:reaction, reactable: article, user: user)
        reaction.update_columns(category: "thumbsdown")
        date = format_date(reaction.created_at)
        analytics_service = described_class.new(user, start_date: date)
        expect(analytics_service.grouped_by_day[date][:reactions][:total]).to eq(0)
      end

      it "returns the number of reactions by category and zeroes for absent categories", :aggregate_failures do
        reaction = create(:reaction, reactable: article, category: :like, user: user)
        date = format_date(reaction.created_at)
        expect(described_class.new(user, start_date: date).grouped_by_day[date][:reactions]).to include(
          total: 1, like: 1, readinglist: 0, unicorn: 0,
        )

        Reaction.where(reactable: article).delete_all
        create(:reaction, reactable: article, category: :unicorn, user: user)
        expect(described_class.new(user, start_date: date).grouped_by_day[date][:reactions]).to include(
          total: 1, like: 0, readinglist: 0, unicorn: 1,
        )

        create(:reaction, reactable: article, category: :readinglist, user: user)
        expect(described_class.new(user, start_date: date).grouped_by_day[date][:reactions]).to include(
          total: 2, like: 0, readinglist: 1, unicorn: 1,
        )
      end

      it "returns unique reactors per day" do
        insert_reactions(article, :like, :unicorn)
        insert_reactions(article, :like, reactor: second_user)
        date = format_date(Time.current)
        analytics_service = described_class.new(user, start_date: date)
        expect(analytics_service.grouped_by_day[date][:reactions][:unique_reactors]).to eq(2)
      end

      it "ignores anonymous NULL user_id reactions and skips ARRAY_AGG when no Gems exist", :aggregate_failures do
        reactor = second_user
        curator = third_user
        insert_reactions(article, :like, reactor: nil)
        logged_in_reaction = Reaction.find(insert_reactions(article, :like, reactor: reactor))
        date = format_date(logged_in_reaction.created_at)

        queries = []
        callback = lambda do |*, payload|
          next if %w[SCHEMA TRANSACTION].include?(payload[:name])

          queries << payload[:sql] if payload[:sql].include?('"reactions"')
        end

        Rails.cache.clear
        stats_without_gem = nil
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          stats_without_gem = described_class.new(user, start_date: date).grouped_by_day[date][:reactions]
        end

        expect(queries.join(" ")).not_to include("ARRAY_AGG")
        expect(stats_without_gem).to include(total: 2, like: 2, gem: 0, unique_reactors: 1)

        article.update_columns(favorited_by_user_id: reactor.id, favorited_at: logged_in_reaction.created_at)
        Rails.cache.clear
        overlapping = described_class.new(user, start_date: date).grouped_by_day[date][:reactions]
        expect(overlapping).to include(total: 3, like: 2, gem: 1, unique_reactors: 1)

        article.update_columns(favorited_by_user_id: curator.id, favorited_at: logged_in_reaction.created_at)
        Rails.cache.clear
        distinct_gem = described_class.new(user, start_date: date).grouped_by_day[date][:reactions]
        expect(distinct_gem).to include(total: 3, like: 2, gem: 1, unique_reactors: 2)
      end

      it "places reactions and Gems on the weekly-bucketing cutoff day into the same daily bucket",
         :aggregate_failures do
        curator = second_user
        cutoff_time = Time.zone.parse("2019-04-04T12:00:00Z")
        insert_reactions(article, :like, reactor: curator, created_at: cutoff_time)
        article.update_columns(favorited_by_user_id: curator.id, favorited_at: cutoff_time)

        Rails.cache.clear
        raw_grouped = described_class.new(user, start_date: "2019-04-01", end_date: "2019-10-01").grouped_by_day
        expect(raw_grouped["2019-04-04"][:reactions]).to include(total: 2, like: 1, gem: 1, unique_reactors: 1)
        expect(raw_grouped["2019-04-01"][:reactions]).to include(total: 0, like: 0, gem: 0, unique_reactors: 0)

        ArticleActivity.bulk_backfill!([article.id])
        fast_grouped = described_class.new(user, start_date: "2019-04-01", end_date: "2019-10-01").grouped_by_day
        expect(fast_grouped["2019-04-04"][:reactions]).to eq(raw_grouped["2019-04-04"][:reactions])
        expect(fast_grouped["2019-04-01"][:reactions]).to eq(raw_grouped["2019-04-01"][:reactions])
      end
    end

    describe "follows stats for a specific day" do
      it "returns the total number of follows" do
        follow = insert_follow(followable: user)
        date = format_date(follow.created_at)
        analytics_service = described_class.new(user, start_date: date)
        expected_stats = { total: 1 }
        expect(analytics_service.grouped_by_day[date][:follows]).to eq(expected_stats)
      end

      it "only counts follows inside the requested range" do
        insert_follow(followable: user, follower: second_user, created_at: Time.zone.parse("2019-04-02T23:59:00Z"))
        insert_follow(followable: user, follower: third_user, created_at: Time.zone.parse("2019-04-03T00:01:00Z"))
        insert_follow(followable: user, follower: fourth_user, created_at: Time.zone.parse("2019-04-10T12:00:00Z"))

        stats = described_class.new(user, start_date: "2019-04-01", end_date: "2019-04-02").grouped_by_day

        expect(stats.keys).to eq(%w[2019-04-01 2019-04-02])
        expect(stats.values.sum { |day| day[:follows][:total] }).to eq(1)
      end

      it "keeps counting follows from earlier in the first weekly bucket" do
        # 2019-04-01 is a Monday; a > DAILY_HISTORY_DAYS range starting mid-week
        # snaps the first bucket back to that Monday.
        insert_follow(followable: user, created_at: Time.zone.parse("2019-04-01T13:00:00Z"))

        stats = described_class.new(user, start_date: "2019-04-03", end_date: "2019-12-31").grouped_by_day

        expect(stats["2019-04-01"][:follows]).to eq({ total: 1 })
      end
    end

    describe "page views stats for a specific day" do
      include_context "with a published analytics article"

      before { PageView.where(article: article).delete_all }

      it "returns the page view stats structure and zero totals when there are no views", :aggregate_failures do
        analytics_service = described_class.new(user, start_date: "2019-04-01")
        stats = analytics_service.grouped_by_day["2019-04-01"][:page_views]
        expect(stats.keys).to eq(%i[total average_read_time_in_seconds total_read_time_in_seconds])
        expect(stats).to eq(total: 0, average_read_time_in_seconds: 0, total_read_time_in_seconds: 0)
      end

      it "returns the total number of page views from counts_for_number_of_views" do
        pv = create(:page_view, user: user, article: article, counts_for_number_of_views: 5)
        date = format_date(pv.created_at)
        ArticleActivity.find_or_create_by!(article_id: article.id).recompute_all!
        analytics_service = described_class.new(user, start_date: date)
        expect(analytics_service.grouped_by_day[date][:page_views][:total]).to eq(5)
      end

      it "returns the average read time in seconds" do
        create(:page_view, user: user, article: article, time_tracked_in_seconds: 15)
        pv = create(:page_view, user: user, article: article, time_tracked_in_seconds: 45)
        date = format_date(pv.created_at)
        analytics_service = described_class.new(user, start_date: date)
        expect(analytics_service.grouped_by_day[date][
          :page_views][:average_read_time_in_seconds]).to eq(30)
      end

      it "returns the total read time in seconds" do
        create(:page_view, user: user, article: article, time_tracked_in_seconds: 15)
        create(:page_view, user: user, article: article, time_tracked_in_seconds: 45)
        date = format_date(article.created_at)
        analytics_service = described_class.new(user, start_date: date)
        # average read time (30) * total_views (2)
        expect(analytics_service.grouped_by_day[date][
          :page_views][:total_read_time_in_seconds]).to eq(60)
      end

      it "works correctly if the page views contain nil in time_tracked_in_seconds" do
        create(:page_view, user: user, article: article, time_tracked_in_seconds: nil)
        create(:page_view, user: user, article: article, time_tracked_in_seconds: nil)
        date = format_date(article.created_at)
        analytics_service = described_class.new(user, start_date: date)
        expect(analytics_service.grouped_by_day[date][:page_views][:total]).to eq(2)
        expect(analytics_service.grouped_by_day[date][:page_views][:average_read_time_in_seconds]).to eq(0)
        expect(analytics_service.grouped_by_day[date][:page_views][:total_read_time_in_seconds]).to eq(0)
      end
    end
  end

  describe "#referrers" do
    let(:analytics_service) { described_class.new(user) }

    context "when working on domains" do
      include_context "with a published analytics article"

      before { PageView.where(article: article).delete_all }

      it "returns unique domains with a count" do
        url = Faker::Internet.url
        create(:page_view, user: user, article: article, referrer: url)
        create(:page_view, user: user, article: article, referrer: url)
        domains = analytics_service.referrers[:domains]
        expect(domains.first).to eq(domain: Addressable::URI.parse(url).domain, count: 2)
      end

      it "returns unique domains with a count when there is a date range" do
        url = Faker::Internet.url
        create(:page_view, user: user, article: article, referrer: url)
        create(:page_view, user: user, article: article, referrer: url)
        date = format_date(article.created_at)
        analytics_service = described_class.new(user, start_date: date)
        domains = analytics_service.referrers[:domains]
        expect(domains.first).to eq(domain: Addressable::URI.parse(url).domain, count: 2)
      end

      it "returns nothing if there is no data" do
        expect(analytics_service.referrers[:domains]).to be_empty
      end

      it "returns the domains ordered by number of views and respects top limit", :aggregate_failures do
        other_url = Faker::Internet.url(host: "forem.dev")
        create_list(:page_view, 2, user: user, article: article, referrer: other_url)
        top_url = Faker::Internet.url
        create_list(:page_view, 3, user: user, article: article, referrer: top_url, counts_for_number_of_views: 10)

        top_entry = { domain: Addressable::URI.parse(top_url).domain, count: 30 }
        other_entry = { domain: Addressable::URI.parse(other_url).domain, count: 2 }
        expect(analytics_service.referrers[:domains]).to eq([top_entry, other_entry])
        expect(analytics_service.referrers(top: 1)[:domains]).to eq([top_entry])
      end

      it "returns 20 domains at most by default" do
        now = Time.current
        PageView.insert_all!(
          Array.new(21) do |n|
            { user_id: user.id, article_id: article.id, domain: "fakeurl#{n}.com", created_at: now, updated_at: now }
          end,
        )
        expect(analytics_service.referrers[:domains].size).to eq(20)
      end
    end
  end

  describe "#top_contributors" do
    include_context "with a published analytics article"

    let(:analytics_service) { described_class.new(user) }
    let(:contributor) { second_user }

    it "returns an empty array when there are no articles" do
      expect(described_class.new(build_stubbed(:user)).top_contributors).to eq([])
    end

    it "excludes self-interactions, readinglist reactions, and comments with score <= 0" do
      create(:reaction, reactable: article, category: :like, user: user)
      create(:reaction, reactable: article, category: :readinglist, user: contributor)
      insert_comment(article: article, author: contributor, score: 0)
      insert_comment(article: article, author: user, score: 1)
      expect(analytics_service.top_contributors).to eq([])
    end

    it "includes reactions, weights comments at 6x, combines both, and returns profile data", :aggregate_failures do
      reaction = create(:reaction, reactable: article, category: :like, user: contributor)
      result = analytics_service.top_contributors
      expect(result.length).to eq(1)
      expect(result.first).to include(
        :user_id, :name, :profile_image,
        username: contributor.username, reactions_count: 1, comments_count: 0, score: 1
      )

      insert_comment(article: article, author: contributor, score: 1)
      combined = analytics_service.top_contributors
      expect(combined.length).to eq(1)
      expect(combined.first).to include(reactions_count: 1, comments_count: 1, score: 7)

      reaction.destroy!
      comment_only = analytics_service.top_contributors
      expect(comment_only.first).to include(reactions_count: 0, comments_count: 1, score: 6)
    end

    it "orders by score descending with gems at 8x, comments at 6x, and reactions at 1x", :aggregate_failures do
      user_b = third_user
      user_c = fourth_user
      insert_article(user: user, favorited_by_user_id: user_c.id, favorited_at: Time.current)

      create(:reaction, reactable: article, category: :like, user: contributor) # score 1
      insert_comment(article: article, author: user_b, score: 1) # score 6

      result = analytics_service.top_contributors
      expect(result.pluck(:username)).to eq([user_c.username, user_b.username, contributor.username])
      expect(result.first).to include(gems_count: 1, comments_count: 0, reactions_count: 0, score: 8)
      expect(analytics_service.top_contributors(limit: 1).pluck(:username)).to eq([user_c.username])

      insert_comment(article: article, author: user_b, score: 1) # 2 comments = 12 > 1 gem = 8
      expect(analytics_service.top_contributors.first[:username]).to eq(user_b.username)
    end

    it "works with organization owner" do
      add_membership(organization, user, "member")
      org_article = insert_article(user: user, organization: organization)
      create(:reaction, reactable: org_article, category: :like, user: contributor)
      service = described_class.new(organization)
      result = service.top_contributors
      expect(result.length).to eq(1)
      expect(result.first[:username]).to eq(contributor.username)
    end

    it "uses preloaded article_ids instead of embedding an articles subquery" do
      create(:reaction, reactable: article, category: :like, user: contributor)
      queries = []
      callback = lambda do |*, payload|
        queries << payload[:sql] if payload[:sql].include?("UNION ALL")
      end

      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        analytics_service.top_contributors
      end

      expect(queries.first).not_to include('SELECT "articles"."id" FROM "articles"')
    end
  end

  describe "#follower_engagement" do
    include_context "with a published analytics article"

    let(:analytics_service) { described_class.new(user) }
    let(:follower) { second_user }

    it "returns zero ratio when user has no followers" do
      insert_article(user: second_user)
      service = described_class.new(second_user)
      expect(service.follower_engagement).to eq({ total_followers: 0, engaged_followers: 0, ratio: 0.0 })
    end

    it "excludes unengaged, readinglist, low-score comment, blocked-follower, and non-follower activity",
       :aggregate_failures do
      insert_follow(follower: follower, followable: user, blocked: false)
      expect(analytics_service.follower_engagement).to eq(total_followers: 1, engaged_followers: 0, ratio: 0.0)

      blocked_follower = third_user
      insert_follow(follower: blocked_follower, followable: user, blocked: true)
      insert_reactions(article, :readinglist, reactor: follower)
      insert_comment(article: article, author: follower, score: 0)
      insert_reactions(article, :like, reactor: blocked_follower)
      insert_reactions(article, :like, reactor: fourth_user)

      expect(analytics_service.follower_engagement).to eq(total_followers: 1, engaged_followers: 0, ratio: 0.0)
    end

    it "counts followers who reacted or commented once and calculates ratio with multiple followers",
       :aggregate_failures do
      insert_follow(follower: follower, followable: user, blocked: false)
      comment = insert_comment(article: article, author: follower, score: 1)
      expect(analytics_service.follower_engagement).to eq(total_followers: 1, engaged_followers: 1, ratio: 100.0)

      create(:reaction, reactable: article, category: :like, user: follower)
      expect(analytics_service.follower_engagement).to eq(total_followers: 1, engaged_followers: 1, ratio: 100.0)

      comment.delete
      expect(analytics_service.follower_engagement).to eq(total_followers: 1, engaged_followers: 1, ratio: 100.0)

      insert_follow(follower: third_user, followable: user, blocked: false)
      insert_follow(follower: fourth_user, followable: user, blocked: false)
      expect(analytics_service.follower_engagement).to eq(total_followers: 3, engaged_followers: 1, ratio: 33.3)

      article.update_columns(favorited_by_user_id: third_user.id, favorited_at: Time.current)
      expect(analytics_service.follower_engagement).to eq(total_followers: 3, engaged_followers: 2, ratio: 66.7)
    end

    it "works with organization owner" do
      add_membership(organization, user, "member")
      org_article = insert_article(user: user, organization: organization)
      org_follower = third_user
      insert_follow(follower: org_follower, followable: organization, blocked: false)
      create(:reaction, reactable: org_article, category: :like, user: org_follower)
      service = described_class.new(organization)
      result = service.follower_engagement
      expect(result[:total_followers]).to eq(1)
      expect(result[:engaged_followers]).to eq(1)
    end
  end

  describe "#grouped_by_day_json and #dashboard_json" do
    include_context "with a published analytics article"

    it "matches the Ruby hash serialization with ArticleActivity rows and falls back when native returns nil",
       :aggregate_failures do
      ArticleActivity.create!(
        article: article,
        total_page_views: 15,
        total_reactions: 2,
        total_comments: 1,
        daily_page_views: {
          "2019-04-01" => { "total" => 10, "sum_read_seconds" => 150, "logged_in_count" => 5 },
          "2019-03-01" => { "total" => 5, "sum_read_seconds" => 100, "logged_in_count" => 2 }
        },
        daily_reactions: {
          "2019-04-01" => {
            "total" => 2, "like" => 1, "readinglist" => 0, "unicorn" => 1,
            "exploding_head" => 0, "raised_hands" => 0, "fire" => 0, "reactor_ids" => [10, 20]
          }
        },
        daily_comments: { "2019-04-01" => 1 },
        daily_referrers: {
          "2019-04-01" => {
            "dev.to" => 7,
            "a<b&c>.test" => 5,
            'quote"slash\\domain.io' => 4,
            "café.dev" => 3,
            "日本語.jp" => 2
          }
        },
      )

      curator = second_user
      article.update_columns(favorited_by_user_id: curator.id, favorited_at: Time.zone.parse("2019-04-01T15:00:00Z"))

      service = described_class.new(user, start_date: "2019-04-01", end_date: "2019-04-02")
      expected_grouped = service.grouped_by_day
      native_grouped_json = service.grouped_by_day_json
      expect(native_grouped_json).to eq(expected_grouped.to_json)

      expected_dashboard = {
        historical: expected_grouped,
        totals: service.totals(ignore_date_range: true),
        referrers: service.referrers,
        top_contributors: service.top_contributors,
        follower_engagement: service.follower_engagement,
        start_date_floor: service.start_date_floor.iso8601
      }
      native_dashboard_json = service.dashboard_json
      expect(native_dashboard_json).to eq(expected_dashboard.to_json)
      expect(native_dashboard_json).to include('a\u003cb\u0026c\u003e.test', "café.dev", "日本語.jp")

      allow(ForemNative).to receive_messages(
        analytics_aggregate_totals: nil,
        analytics_aggregate_referrers: nil,
        analytics_aggregate_grouped_by_day: nil,
        analytics_grouped_by_day_json: nil,
        analytics_dashboard_json: nil,
      )
      fallback_service = described_class.new(user, start_date: "2019-04-01", end_date: "2019-04-02")
      expect(fallback_service.grouped_by_day).to eq(expected_grouped)
      expect(fallback_service.totals(ignore_date_range: true)).to eq(expected_dashboard[:totals])
      expect(fallback_service.referrers).to eq(expected_dashboard[:referrers])
      expect(fallback_service.dashboard_json).to eq(native_dashboard_json)
    end
  end

  describe "unpublished and draft articles" do
    let(:org) { organization }

    it "retains historical activity for previously published unpublished articles across user and org scopes",
       :aggregate_failures do
      unpublished_post = insert_article(user: user, organization: org, published: false, published_at: 3.days.ago,
                                        nth_published_by_author: 1, page_views_count: 12)
      create(:page_view, user: user, article: unpublished_post, counts_for_number_of_views: 12)
      insert_reactions(unpublished_post, :like, reactor: second_user)
      insert_comment(article: unpublished_post, author: second_user, score: 2)

      never_published_draft = insert_article(user: user, organization: org, published: false,
                                             published_at: nil, page_views_count: 99)
      create(:page_view, user: user, article: never_published_draft, counts_for_number_of_views: 99)

      scheduled_post = insert_article(user: user, organization: org, published: true,
                                      published_at: 2.days.from_now, page_views_count: 99)
      create(:page_view, user: user, article: scheduled_post, counts_for_number_of_views: 99)

      user_totals = described_class.new(user).totals
      expect(user_totals.dig(:page_views, :total)).to eq(12)
      expect(user_totals.dig(:reactions, :total)).to eq(1)
      expect(user_totals.dig(:comments, :total)).to eq(1)

      org_totals = described_class.new(org).totals
      expect(org_totals.dig(:page_views, :total)).to eq(12)

      article_service = described_class.new(user, article_id: unpublished_post.id, default_start_to_floor: true)
      expect(article_service.totals.dig(:page_views, :total)).to eq(12)
      expect(article_service.start_date_floor).to eq(unpublished_post.published_at.to_date)

      org_article_service = described_class.new(org, article_id: unpublished_post.id, default_start_to_floor: true)
      expect(org_article_service.totals.dig(:page_views, :total)).to eq(12)
    end

    it "uses created_at as start_date_floor for never-published drafts and scheduled articles", :aggregate_failures do
      draft = insert_article(user: user, published: false, published_at: nil, created_at: 2.days.ago)
      scheduled = insert_article(user: user, published: true, published_at: 3.days.from_now, created_at: 1.day.ago)

      draft_service = described_class.new(user, article_id: draft.id, default_start_to_floor: true)
      expect(draft_service.start_date_floor).to eq(draft.created_at.to_date)
      expect(draft_service.totals.dig(:page_views, :total)).to eq(0)

      scheduled_service = described_class.new(user, article_id: scheduled.id, default_start_to_floor: true)
      expect(scheduled_service.start_date_floor).to eq(scheduled.created_at.to_date)

      expect { described_class.new(second_user, article_id: draft.id) }.to raise_error(
        ArgumentError, I18n.t("services.analytics_service.no_stats")
      )
    end

    it "treats a canceled scheduled post as never published even after its scheduled date passes",
       :aggregate_failures do
      scheduled = create(:article, user: user, organization: org, published: true,
                                   published_at: 1.day.from_now, with_tags: false, with_main_image: false)
      scheduled.update_columns(created_at: 3.days.ago)
      Articles::Unpublish.call(user, scheduled)

      Timecop.travel(2.days.from_now) do
        expect(scheduled.reload.published_at).to be <= Time.current
        expect(scheduled.ever_published?).to be(false)
        expect(Article.ever_published.where(id: scheduled.id)).to be_empty
        expect(described_class.new(user).totals.dig(:page_views, :total)).to eq(0)
        expect(described_class.new(org).totals.dig(:page_views, :total)).to eq(0)

        article_service = described_class.new(user, article_id: scheduled.id, default_start_to_floor: true)
        expect(article_service.start_date_floor).to eq(scheduled.created_at.to_date)
      end
    end

    it "clears nth_published_by_author when canceling a scheduled post with a current or cleared published_at",
       :aggregate_failures do
      scheduled_to_now = create(:published_article, user: user, published_at: 2.days.from_now, tag_list: "")
      expect(scheduled_to_now.nth_published_by_author).to be_positive

      result = Articles::Updater.call(user, scheduled_to_now, { published: false, published_at: Time.current })
      expect(result.success).to be(true)
      expect(scheduled_to_now.reload.nth_published_by_author).to eq(0)
      expect(scheduled_to_now.ever_published?).to be(false)
      expect(Article.ever_published.where(id: scheduled_to_now.id)).to be_empty

      scheduled_to_nil = create(:published_article, user: user, published_at: 2.days.from_now, tag_list: "")
      result = Articles::Updater.call(user, scheduled_to_nil, { published: false, published_at: nil })
      expect(result.success).to be(true)
      expect(scheduled_to_nil.reload.nth_published_by_author).to eq(0)
      expect(scheduled_to_nil.ever_published?).to be(false)
      expect(Article.ever_published.where(id: scheduled_to_nil.id)).to be_empty

      live_post = create(:article, :past, user: user, past_published_at: 1.day.ago,
                                          with_tags: false, with_main_image: false)
      original_nth = live_post.nth_published_by_author
      expect(original_nth).to be_positive

      Articles::Unpublish.call(user, live_post)
      expect(live_post.reload.nth_published_by_author).to eq(original_nth)
      expect(live_post.ever_published?).to be(true)
      expect(Article.ever_published.where(id: live_post.id)).to exist
    end
  end
end
