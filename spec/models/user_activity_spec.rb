require "rails_helper"

RSpec.describe UserActivity, type: :model do
  include ActiveSupport::Testing::TimeHelpers

  describe "#set_activity!" do
    let(:user)              { create(:user) }
    let(:organization)      { create(:organization) }
    let(:activity)          { create(:user_activity, user: user) }
    let(:followed_subforem) { create(:subforem) } # Added for testing

    let!(:article1) do
      create(
        :article,
        user:           user,
        organization:   organization,
        subforem_id:    101
      )
    end
    let!(:article2) do
      create(
        :article,
        user:           user,
        organization:   organization,
        subforem_id:    202
      )
    end

    before do
      allow_any_instance_of(Article).to receive(:cached_tag_list) do |instance|
        case instance.id
        when article1.id then ["tag1", "tag2"]
        when article2.id then ["tag2", "tag3"]
        else []
        end
      end

      allow_any_instance_of(Article).to receive(:cached_label_list) do |instance|
        case instance.id
        when article1.id then ["label1"]
        when article2.id then ["label2"]
        else []
        end
      end

      allow(user).to receive(:cached_followed_tag_names).and_return(
        ["all_tag1", "all_tag2", "all_tag3", "all_tag4", "all_tag5", "all_tag6"]
      )
    end

    context "when there are page views with a mix of tracked times" do
      let!(:page_view1) do
        create(
          :page_view,
          user:                    user,
          article_id:              article1.id,
          created_at:              2.hours.ago,
          time_tracked_in_seconds: 120
        )
      end
      let!(:page_view2) do
        create(
          :page_view,
          user:                    user,
          article_id:              article2.id,
          created_at:              1.hour.ago,
          time_tracked_in_seconds: 30
        )
      end
      let!(:page_view3) do
        create(
          :page_view,
          user:                    user,
          article_id:              article2.id,
          created_at:              30.minutes.ago,
          time_tracked_in_seconds: 100
        )
      end
      let!(:page_view_exact_threshold) do
        create(
          :page_view,
          user:                    user,
          article_id:              article1.id,
          created_at:              15.minutes.ago,
          time_tracked_in_seconds: 44
        )
      end
      let!(:page_view_above_threshold) do
        create(
          :page_view,
          user:                    user,
          article_id:              article1.id,
          created_at:              10.minutes.ago,
          time_tracked_in_seconds: 45
        )
      end

      let(:other_user) { create(:user) }
      let(:other_org)  { create(:organization) }

      before do
        # Set up follow relationships for alltime_* attributes
        create(:follow, follower: user, followable: other_user)
        create(:follow, follower: user, followable: other_org)
        create(:follow, follower: user, followable: followed_subforem) # Added follow for subforem

        travel_to(Time.current) { activity.set_activity! }
      end

      it "sets last_activity_at and derives recent_* and relevant_tags from views tracked over 29 seconds",
         :aggregate_failures do
        expect(activity.last_activity_at).to be_within(3.seconds).of(Time.current)

        # Every view above (30s, 44s, 45s, 100s, 120s) clears the > 29 second threshold.
        good_article_ids = [
          page_view1.article_id,
          page_view2.article_id,
          page_view3.article_id,
          page_view_exact_threshold.article_id,
          page_view_above_threshold.article_id,
        ].uniq
        recent_articles = Article.where(id: good_article_ids)

        expect(activity.recent_tags).to match_array(recent_articles.map(&:cached_tag_list).flatten.uniq)
        expect(activity.recent_labels).to match_array(recent_articles.map(&:cached_label_list).flatten.uniq)
        expect(activity.recent_organizations).to match_array(recent_articles.map(&:organization_id).uniq)
        expect(activity.recent_users).to match_array(recent_articles.map(&:user_id).uniq)
        expect(activity.recent_subforems).to contain_exactly(article1.subforem_id, article2.subforem_id)

        # default: first 5 of each; custom limits: first N of each
        expect(activity.relevant_tags).to eq(activity.recent_tags.first(5) + activity.alltime_tags.first(5))
        expect(activity.relevant_tags(2, 4)).to eq(activity.recent_tags.first(2) + activity.alltime_tags.first(4))
      end

      it "populates alltime_* attributes from followed tags, follows, and reading list reactions",
         :aggregate_failures do
        expect(activity.alltime_tags).to eq(user.cached_followed_tag_names)
        expect(activity.alltime_users).to contain_exactly(other_user.id)
        expect(activity.alltime_organizations).to contain_exactly(other_org.id)
        expect(activity.alltime_subforems).to contain_exactly(followed_subforem.id)
        expect(activity.alltime_reading_list_articles).to be_empty

        create(:reaction, category: "readinglist", user: user, reactable: article1)
        activity.set_activity!
        expect(activity.alltime_reading_list_articles).to contain_exactly(article1.id)
      end

      it "keeps page view, article, and follows queries lean", :aggregate_failures do
        create(:follow, follower: user, followable: create(:tag))
        queries = []
        callback = ->(*, payload) { queries << payload[:sql] }
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { activity.set_activity }

        # Stores the most recent page views in descending order without a bare created_at index scan
        page_view_queries = queries.grep(/FROM "page_views"/)
        expect(page_view_queries.size).to eq(1)
        expect(page_view_queries.first).to include("ORDER BY (page_views.created_at + INTERVAL '0 seconds') DESC")
        expected = user.page_views
          .order(created_at: :desc)
          .limit(20)
          .pluck(:article_id, :created_at, :time_tracked_in_seconds)
        expect(activity.recently_viewed_articles.map(&:first)).to eq(expected.map(&:first))

        # Does not load heavy article columns when computing recent_* aggregations
        article_queries = queries.grep(/FROM "articles"/)
        expect(article_queries).not_to be_empty
        expect(article_queries).to all(satisfy { |sql| sql.exclude?("body_markdown") && sql.exclude?(%("articles".*)) })

        # Loads followed users, organizations and subforems in a single follows query (tag follows excluded)
        follows_queries = queries.grep(/\ASELECT .* FROM "follows"/)
        expect(follows_queries.size).to eq(1)
        expect(activity.alltime_users).to contain_exactly(other_user.id)
        expect(activity.alltime_organizations).to contain_exactly(other_org.id)
        expect(activity.alltime_subforems).to contain_exactly(followed_subforem.id)
      end
    end

    context "when a UserActivity already exists for the user" do
      let!(:existing_activity) do
        create(:user_activity, user: user, last_activity_at: 1.day.ago)
      end

      before do
        create(
          :page_view,
          user:                    user,
          article_id:              article1.id,
          created_at:              1.hour.ago,
          time_tracked_in_seconds: 120
        )
        existing_activity.set_activity!
      end

      it "updates the same record instead of creating a new one" do
        expect(UserActivity.where(user: user).count).to eq(1)
        expect(existing_activity.last_activity_at).to be_within(1.second)
          .of(Time.current)
      end
    end
  end

  describe ".update_reading_list_articles_for" do
    let(:user) { create(:user) }
    let(:article1) { create(:article) }
    let(:article2) { create(:article) }

    it "creates user_activity if missing and updates alltime_reading_list_articles" do
      create(:reaction, category: "readinglist", user: user, reactable: article1)
      create(:reaction, category: "readinglist", user: user, reactable: article2)

      expect {
        described_class.update_reading_list_articles_for(user.id)
      }.to change(described_class, :count).by(1)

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