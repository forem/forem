require "rails_helper"

RSpec.describe UserActivity do
  include ActiveSupport::Testing::TimeHelpers

  describe "#set_activity!" do
    let(:user)              { create(:user, :without_profile, profile_image: nil) }
    let(:organization)      { create(:organization) }
    let(:activity)          { create(:user_activity, user: user) }
    let(:followed_subforem) { create(:subforem) }

    let(:article1) do
      create(:article, user: user, organization: organization, subforem_id: 101,
                       with_tags: false, with_main_image: false)
        .tap { |a| a.update_columns(cached_tag_list: "tag1, tag2", cached_label_list: ["label1"]) }
    end
    let(:article2) do
      create(:article, user: user, organization: organization, subforem_id: 202,
                       with_tags: false, with_main_image: false)
        .tap { |a| a.update_columns(cached_tag_list: "tag2, tag3", cached_label_list: ["label2"]) }
    end

    before do
      allow(user).to receive(:cached_followed_tag_names).and_return(
        %w[all_tag1 all_tag2 all_tag3 all_tag4 all_tag5 all_tag6],
      )
    end

    context "when there are page views with a mix of tracked times" do
      let(:other_user) { create(:user, :without_profile, profile_image: nil) }
      let(:other_org)  { create(:organization) }

      it "populates recent, alltime, and reading-list activity with bounded queries and combines relevant tags",
         :aggregate_failures do
        now = Time.current
        page_view_rows = [
          [article1.id, 120, 2.hours], [article2.id, 30, 1.hour], [article2.id, 100, 30.minutes],
          [article1.id, 44, 15.minutes], [article1.id, 45, 10.minutes]
        ].map do |article_id, seconds, offset|
          { user_id: user.id, article_id: article_id, time_tracked_in_seconds: seconds,
            created_at: now - offset, updated_at: now - offset }
        end
        PageView.insert_all!(page_view_rows)

        # Set up follow relationships (including a non-fetched Tag follow) and reading list reaction
        create(:follow, follower: user, followable: other_user)
        create(:follow, follower: user, followable: other_org)
        create(:follow, follower: user, followable: followed_subforem)
        create(:follow, follower: user, followable: create(:tag))
        create(:reaction, category: "readinglist", user: user, reactable: article1)

        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }

        travel_to(now) do
          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { activity.set_activity! }
        end

        expect(activity.last_activity_at).to be_within(3.seconds).of(now)

        page_view_queries = queries.grep(/FROM "page_views"/)
        expect(page_view_queries.size).to eq(1)
        expect(page_view_queries.first).to include("ORDER BY (page_views.created_at + INTERVAL '0 seconds') DESC")

        expected = user.page_views
          .order(created_at: :desc)
          .limit(20)
          .pluck(:article_id, :created_at, :time_tracked_in_seconds)
        expect(activity.recently_viewed_articles.map(&:first)).to eq(expected.map(&:first))

        expect(activity.recent_tags).to contain_exactly("tag1", "tag2", "tag3")
        expect(activity.recent_labels).to contain_exactly("label1", "label2")
        expect(activity.recent_organizations).to contain_exactly(organization.id)
        expect(activity.recent_users).to contain_exactly(user.id)
        expect(activity.recent_subforems).to contain_exactly(article1.subforem_id, article2.subforem_id)

        article_queries = queries.grep(/FROM "articles"/)
        expect(article_queries).not_to be_empty
        expect(article_queries).to all(
          satisfy { |sql| sql.exclude?("body_markdown") && sql.exclude?('"articles".*') },
        )

        follows_queries = queries.grep(/\ASELECT .* FROM "follows"/)
        expect(follows_queries.size).to eq(1)

        expect(activity.alltime_tags).to eq(user.cached_followed_tag_names)
        expect(activity.alltime_users).to contain_exactly(other_user.id)
        expect(activity.alltime_organizations).to contain_exactly(other_org.id)
        expect(activity.alltime_subforems).to contain_exactly(followed_subforem.id)
        expect(activity.alltime_reading_list_articles).to contain_exactly(article1.id)

        expect(activity.relevant_tags).to eq(
          activity.recent_tags.first(5) + activity.alltime_tags.first(5),
        )
        expect(activity.relevant_tags(2, 4)).to eq(
          activity.recent_tags.first(2) + activity.alltime_tags.first(4),
        )
      end
    end

    context "when a UserActivity already exists for the user" do
      let!(:existing_activity) do
        create(:user_activity, user: user, last_activity_at: 1.day.ago)
      end

      before do
        create(
          :page_view,
          user: user,
          article: article1,
          created_at: 1.hour.ago,
          time_tracked_in_seconds: 120,
        )
        existing_activity.set_activity!
      end

      it "updates the same record instead of creating a new one", :aggregate_failures do
        expect(described_class.where(user: user).count).to eq(1)
        expect(existing_activity.last_activity_at).to be_within(1.second)
          .of(Time.current)
      end
    end
  end

  describe ".update_reading_list_articles_for" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }
    let(:article1) { create(:article, user: user, with_tags: false, with_main_image: false) }
    let(:article2) { create(:article, user: user, with_tags: false, with_main_image: false) }

    it "creates user_activity if missing and updates alltime_reading_list_articles" do
      create(:reaction, category: "readinglist", user: user, reactable: article1)
      create(:reaction, category: "readinglist", user: user, reactable: article2)

      expect do
        described_class.update_reading_list_articles_for(user.id)
      end.to change(described_class, :count).by(1)

      user_activity = described_class.find_by(user_id: user.id)
      expect(user_activity.alltime_reading_list_articles).to contain_exactly(article1.id, article2.id)
    end

    it "updates existing user_activity record's alltime_reading_list_articles" do
      user_activity = create(:user_activity, user: user, alltime_reading_list_articles: [])
      create(:reaction, category: "readinglist", user: user, reactable: article1)

      described_class.update_reading_list_articles_for(user.id)

      expect(user_activity.reload.alltime_reading_list_articles).to contain_exactly(article1.id)
    end

    it "stores all reading list article IDs without limit" do
      user_activity = create(:user_activity, user: user, alltime_reading_list_articles: [])
      reactions_data = (1..1005).map do |n|
        {
          user_id: user.id,
          category: "readinglist",
          reactable_type: "Article",
          reactable_id: n,
          status: "valid",
          created_at: Time.current,
          updated_at: Time.current
        }
      end
      Reaction.insert_all(reactions_data)

      described_class.update_reading_list_articles_for(user.id)

      expect(user_activity.reload.alltime_reading_list_articles.length).to eq(1005)
    end
  end

  describe "associations" do
    it { is_expected.to belong_to(:user) }
  end
end
