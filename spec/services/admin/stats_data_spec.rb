require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Admin::StatsData do
  describe "#call" do
    let_it_be(:user, refind: true) do
      RequestStore.clear!
      create(:user, :without_profile, profile_image: nil,
                                      created_at: Time.utc(2020, 1, 1),
                                      registered_at: Time.utc(2020, 1, 1))
    end

    def insert_article(published_at:, author: user)
      now = Time.current.utc
      token = SecureRandom.hex(4)
      slug = "stats-article-#{token}"
      id = Article.insert_all!(
        [{
          user_id: author.id,
          title: "Stats Article #{token}",
          slug: slug,
          path: "/#{author.username}/#{slug}",
          published: true,
          published_at: published_at.utc,
          created_at: now,
          updated_at: now
        }],
        returning: %i[id],
      ).rows.first.first
      Article.find(id)
    end

    def create(name, *traits, **options)
      return super(:user, :without_profile, *traits, profile_image: nil, **options) if name == :user

      if name == :article && (traits - [:past]).empty?
        published_at = traits.include?(:past) ? options.fetch(:past_published_at, Time.current) : Time.current
        return insert_article(published_at: published_at, author: options.fetch(:user, user))
      end

      super
    end

    before do
      # Clean up to avoid test pollution while preserving the shared historical author
      Article.delete_all
      Comment.delete_all
      Reaction.delete_all
      User.where.not(id: user.id).delete_all
    end

    def capture_sql(pattern)
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        next if payload[:name] == "SCHEMA"

        queries << payload[:sql] if payload[:sql].include?(pattern)
      end
      [yield, queries]
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    it "returns stats for the specified period", :aggregate_failures do
      article1 = create(:article, :past, past_published_at: 3.days.ago, user: user)
      article2 = create(:article, :past, past_published_at: 5.days.ago, user: user)
      article3 = create(:article, :past, past_published_at: 10.days.ago, user: user)
      create(:comment, commentable: article1, created_at: 2.days.ago, user: user)
      create(:comment, commentable: article3, created_at: 12.days.ago, user: user)
      create(:reaction, reactable: article2, created_at: 4.days.ago, user: user)

      # Create a new user within the time period
      create(:user, created_at: 1.day.ago, registered_at: 1.day.ago)

      stats = described_class.new(7).call

      expect(stats[:published_posts]).to eq(2)
      expect(stats[:comments]).to eq(1)
      expect(stats[:public_reactions]).to eq(1)
      expect(stats[:new_users]).to eq(1)
      expect(stats[:period]).to eq(7)
    end

    it "returns stats for 30 days", :aggregate_failures do
      create(:article, :past, past_published_at: 15.days.ago, user: user)
      create(:article, :past, past_published_at: 35.days.ago, user: user)

      stats = described_class.new(30).call

      expect(stats[:published_posts]).to eq(1)
      expect(stats[:period]).to eq(30)
    end

    it "returns stats for 90 days", :aggregate_failures do
      create(:article, :past, past_published_at: 50.days.ago, user: user)
      create(:article, :past, past_published_at: 100.days.ago, user: user)

      stats = described_class.new(90).call

      expect(stats[:published_posts]).to eq(1)
      expect(stats[:period]).to eq(90)
    end

    it "defaults to 7 days if no period is specified" do
      stats = described_class.new.call

      expect(stats[:period]).to eq(7)
    end

    it "includes data from the start of the period to now" do
      # Create article at exactly 7 days ago (UTC beginning of day)
      create(:article, :past, past_published_at: 7.days.ago.utc.beginning_of_day, user: user)
      # Create article at 8 days ago (should not be included)
      create(:article, :past, past_published_at: 8.days.ago, user: user)

      stats = described_class.new(7).call

      expect(stats[:published_posts]).to eq(1)
    end

    it "aligns period boundaries to UTC even when Time.zone is non-UTC" do
      Time.use_zone("Asia/Tokyo") do
        Timecop.freeze(Time.utc(2026, 6, 15, 18, 0, 0)) do
          create(:article, :past, past_published_at: Time.utc(2026, 6, 8, 0, 0, 0), user: user)
          create(:article, :past, past_published_at: Time.utc(2026, 6, 7, 23, 59, 59), user: user)

          expect(described_class.new(7).call[:published_posts]).to eq(1)
        end
      end
    end

    it "counts only public reactions" do
      article = create(:article, user: user)
      create(:reaction, reactable: article, created_at: 2.days.ago, category: "like", user: user)
      create(:reaction, reactable: article, created_at: 3.days.ago, category: "unicorn", user: user)
      create(:reaction, reactable: article, created_at: 1.day.ago, category: "readinglist", user: user)

      stats = described_class.new(7).call

      expect(stats[:public_reactions]).to eq(2)
    end

    it "counts new_users via created_at without registered_at and excludes unregistered users", :aggregate_failures do
      create(:user, created_at: 10.days.ago, registered_at: 10.days.ago)
      create(:user, created_at: 2.days.ago, registered_at: 2.days.ago)
      create(:user, :invited, created_at: 2.days.ago)
      create(:user, :invited, created_at: Time.current)

      stats, queries = capture_sql('FROM "users"') { described_class.new(7).call }

      expect(stats[:new_users]).to eq(1)
      expect(queries).not_to be_empty
      expect(queries).to all(include("created_at"))
      expect(queries).to all(satisfy { |sql| sql.exclude?("registered_at") })
    end

    it "caches completed historical days and only re-queries today on subsequent calls", :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

      article_past = create(:article, :past, past_published_at: 3.days.ago, user: user)
      create(:comment, commentable: article_past, created_at: 2.days.ago, user: user)
      create(:reaction, reactable: article_past, created_at: 2.days.ago, category: "like", user: user)
      create(:user, created_at: 2.days.ago, registered_at: 2.days.ago)

      first_stats = described_class.new(7).call
      expect(first_stats).to eq(
        published_posts: 1,
        comments: 1,
        public_reactions: 1,
        new_users: 1,
        period: 7,
      )

      article_today = create(:article, :past, past_published_at: Time.current, user: user)
      create(:comment, commentable: article_today, created_at: Time.current, user: user)
      create(:reaction, reactable: article_today, created_at: Time.current, category: "like", user: user)
      create(:user, created_at: Time.current, registered_at: Time.current)

      second_stats, queries = capture_sql("COUNT(*)") { described_class.new(7).call }

      expect(second_stats).to eq(
        published_posts: 2,
        comments: 2,
        public_reactions: 2,
        new_users: 2,
        period: 7,
      )
      expect(queries.size).to eq(5)
      expect(queries).to all(satisfy { |sql| sql.exclude?("GROUP BY") })
    end

    it "does not double-count records at the beginning_of_day boundary", :aggregate_failures do
      boundary = Time.current.utc.beginning_of_day
      create(:article, :past, past_published_at: boundary, user: user)
      create(:user, created_at: boundary, registered_at: boundary)

      stats = described_class.new(7).call

      expect(stats[:published_posts]).to eq(1)
      expect(stats[:new_users]).to eq(1)
    end

    it "reuses cached daily counts across periods and UTC day rollovers in bounded chunks", :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

      Timecop.freeze(Time.utc(2026, 6, 15, 12, 0, 0)) do
        create(:article, :past, past_published_at: 20.days.ago, user: user)
        create(:article, :past, past_published_at: 2.days.ago, user: user)
        create(:article, :past, past_published_at: Time.current, user: user)

        expect(described_class.new(7).call[:published_posts]).to eq(2)

        thirty_day_stats, article_queries = capture_sql('FROM "articles"') { described_class.new(30).call }

        expect(thirty_day_stats[:published_posts]).to eq(3)
        # 23 missing historical days split into 2 chunks (14 + 9 days) + 1 query for today
        expect(article_queries.size).to eq(3)
        expect(article_queries.count { |sql| sql.include?("GROUP BY") }).to eq(2)
      end

      Timecop.freeze(Time.utc(2026, 6, 16, 1, 0, 0)) do
        next_day_stats, rollover_queries = capture_sql('FROM "articles"') { described_class.new(30).call }

        expect(next_day_stats[:published_posts]).to eq(3)
        # Only 1 newly completed day + 1 query for today (no GROUP BY chunk needed)
        expect(rollover_queries.size).to eq(2)
        expect(rollover_queries).to all(satisfy { |sql| sql.exclude?("GROUP BY") })
      end

      # After 24h, recent completed days expire so retroactive deletions self-heal while older days stay cached
      Timecop.freeze(Time.utc(2026, 6, 16, 13, 0, 0)) do
        Article.where(published_at: Time.utc(2026, 6, 13, 0, 0, 0)...Time.utc(2026, 6, 14, 0, 0, 0)).delete_all

        expect(described_class.new(30).call[:published_posts]).to eq(2)
      end
    end

    it "invalidates cached daily stats when delayed invitations complete registration", :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)

      Timecop.freeze(Time.utc(2026, 6, 15, 12, 0, 0)) do
        invited_ar = create(:user, :invited, created_at: Time.utc(2026, 6, 10, 12, 0, 0))
        invited_magic = create(:user, :invited, created_at: Time.utc(2026, 6, 11, 12, 0, 0),
                                                confirmed_at: nil, invitation_token: "invite-tok")

        expect(described_class.new(7).call[:new_users]).to eq(0)

        invited_ar.update!(registered: true, registered_at: Time.current)
        expect(described_class.new(7).call[:new_users]).to eq(1)

        MagicLinksController.new.__send__(:confirm_unconfirmed_user!, invited_magic)
        expect(described_class.new(7).call[:new_users]).to eq(2)
      end
    end
  end
end
