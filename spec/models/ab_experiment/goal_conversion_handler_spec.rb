require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe AbExperiment::GoalConversionHandler do
  include FieldTest::Helpers

  before_all { RequestStore.clear! }

  let_it_be(:shared_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:published_article, user: shared_user, tag_list: "") }

  describe ".call" do
    subject(:handler) do
      described_class.new(user: user, goal: goal, experiments: experiments, start_date: start_date)
    end

    let(:user) { shared_user }
    let(:start_date) { 16.days.ago }
    let(:goal) { "non_sense" }
    let(:experiments) { FieldTest.config["experiments"] }

    def insert_page_views(*timestamps)
      now = Time.current
      PageView.insert_all!(
        timestamps.flatten.map { |t| { user_id: user.id, created_at: t, updated_at: now } },
      )
    end

    def insert_comments(*timestamps)
      now = Time.current
      token = SecureRandom.hex(4)
      rows = timestamps.flatten.each_with_index.map do |t, idx|
        body = "Comment #{token} #{idx}"
        { user_id: user.id, commentable_id: article.id, commentable_type: "Article",
          body_markdown: body, processed_html: "<p>#{body}</p>", created_at: t, updated_at: now }
      end
      Comment.insert_all!(rows, returning: %i[id]).rows.flatten
    end

    def insert_reactions(*entries)
      now = Time.current
      rows = entries.map do |e|
        { user_id: user.id, reactable_id: e.fetch(:reactable_id, article.id),
          reactable_type: e.fetch(:reactable_type, "Article"), category: e.fetch(:category),
          status: "valid", points: 1.0, created_at: e.fetch(:created_at), updated_at: now }
      end
      Reaction.insert_all!(rows)
    end

    def call_and_event_names
      FieldTest::Event.delete_all
      handler.call
      FieldTest::Event.pluck(:name)
    end

    context "with no experiments" do
      let(:user) { build_stubbed(:user, :without_profile, profile_image: nil) }
      let(:experiments) { nil }

      it "gracefully handles a case where there are no tests" do
        handler.call
        expect(FieldTest::Event.all.size).to be(0)
      end
    end

    context "with experiment that started to soon for some results" do
      let(:goal) { described_class::USER_CREATES_COMMENT_GOAL }
      let(:experiment_name) { AbExperiment::CURRENT_FEED_STRATEGY_EXPERIMENT }
      let(:start_date) { 8.days.from_now }

      before do
        field_test(experiment_name, participant: user)
      end

      it "registers some events but not others", :aggregate_failures do
        insert_comments((0..3).map { |n| n.days.ago })
        handler.call
        # Only the comment registered; the other one would've registered had the events happened
        # after the experiment start date.
        expect(FieldTest::Event.where(name: goal).count).to eq(1)
        expect(FieldTest::Event
               .where(name: "user_creates_comment_on_at_least_four_different_days_within_a_week")
               .count).to eq(0)
      end
    end

    context "with user who is part of field test and user_creates_comment goal" do
      let(:goal) { described_class::USER_CREATES_COMMENT_GOAL }

      before do
        field_test(AbExperiment::CURRENT_FEED_STRATEGY_EXPERIMENT, participant: user)
      end

      it "records a base conversion and records the 4-day conversion once threshold is met", :aggregate_failures do
        handler.call
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)
        expect(FieldTest::Event.pluck(:name)).to eq([goal])

        insert_comments((0..3).map { |n| n.days.ago })
        handler.call
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)
        expect(FieldTest::Event.last.name)
          .to eq("user_creates_comment_on_at_least_four_different_days_within_a_week")
      end
    end

    context "with user who is part of field test and user_creates_pageview goal" do
      let(:goal) { described_class::USER_CREATES_PAGEVIEW_GOAL }

      before do
        field_test(AbExperiment::CURRENT_FEED_STRATEGY_EXPERIMENT, participant: user)
        Timecop.freeze(Time.current.utc.at_noon)
      end

      after { Timecop.return }

      it "records day-based pageview conversions as multi-day thresholds are reached", :aggregate_failures do
        insert_page_views(0.days.ago)
        expect(call_and_event_names).to eq([goal])
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)

        insert_page_views(1.day.ago)
        expect(call_and_event_names)
          .to include("user_views_pages_on_at_least_two_different_days_within_a_week")
          .and exclude(
            "user_views_pages_on_at_least_four_different_days_within_a_week",
            "user_views_pages_on_at_least_nine_different_days_within_two_weeks",
            "user_views_pages_on_at_least_twelve_different_hours_within_five_days",
          )

        insert_page_views((2..3).map { |n| n.days.ago })
        expect(call_and_event_names)
          .to include("user_views_pages_on_at_least_four_different_days_within_a_week")
          .and exclude("user_views_pages_on_at_least_nine_different_days_within_two_weeks")

        insert_page_views((4..8).map { |n| n.days.ago })
        expect(call_and_event_names)
          .to include("user_views_pages_on_at_least_nine_different_days_within_two_weeks")
      end

      it "records hour-based pageview conversions only when hourly thresholds are reached", :aggregate_failures do
        insert_page_views((0..1).map { |n| n.hours.ago })
        expect(call_and_event_names)
          .to eq([goal])
          .and exclude(
            "user_views_pages_on_at_least_four_different_hours_within_a_day",
            "user_views_pages_on_at_least_twelve_different_hours_within_five_days",
          )

        insert_page_views(2.hours.ago)
        expect(call_and_event_names)
          .to eq([goal, "user_views_pages_on_at_least_three_different_hours_within_a_day"])
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)

        insert_page_views(3.hours.ago)
        expect(call_and_event_names)
          .to eq([goal, "user_views_pages_on_at_least_three_different_hours_within_a_day",
                  "user_views_pages_on_at_least_four_different_hours_within_a_day"])
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)

        insert_page_views((4..11).map { |n| n.hours.ago })
        expect(call_and_event_names)
          .to include("user_views_pages_on_at_least_twelve_different_hours_within_five_days")
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)
      end
    end

    context "with user who is part of field test and user_creates_article_reaction goal" do
      let(:goal) { described_class::USER_CREATES_ARTICLE_REACTION_GOAL }

      before do
        user.add_role(:trusted)
        field_test(AbExperiment::CURRENT_FEED_STRATEGY_EXPERIMENT, participant: user)
      end

      it "records a base conversion and only converts the 4-day goal for 4 public article reactions within a week",
         :aggregate_failures do
        insert_reactions(
          { category: "like", created_at: 25.hours.ago },
          { category: "unicorn", created_at: 49.hours.ago },
          { category: "exploding_head", created_at: 73.hours.ago },
          { category: "raised_hands", created_at: 217.hours.ago },
        )

        expect(call_and_event_names).to contain_exactly(goal)
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)

        comment_id = insert_comments(Time.current).first
        insert_reactions(
          { category: "vomit", created_at: 97.hours.ago },
          { reactable_id: comment_id, reactable_type: "Comment", category: "like", created_at: 121.hours.ago },
        )

        expect(call_and_event_names).to contain_exactly(goal)

        insert_reactions({ category: "fire", created_at: 97.hours.ago })

        expect(call_and_event_names.sort)
          .to match_array([
            goal,
            "user_creates_article_reaction_on_four_different_days_within_a_week",
          ].sort)
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)
      end
    end

    context "with user who is not part of field test" do
      let(:goal) { described_class::USER_CREATES_COMMENT_GOAL }

      it "does not register a conversion even with qualifying activity", :aggregate_failures do
        handler.call
        expect(FieldTest::Event.all.size).to be(0)

        insert_page_views((0..3).map { |n| n.days.ago })
        described_class.call(
          user: user,
          goal: described_class::USER_CREATES_PAGEVIEW_GOAL,
          experiments: experiments,
          start_date: start_date,
        )
        expect(FieldTest::Event.all.size).to be(0)
      end
    end

    context "with user who is part of field test and user_creates_email_feed_event goal" do
      let(:goal) { described_class::USER_CREATES_EMAIL_FEED_EVENT_GOAL }

      before do
        field_test(AbExperiment::CURRENT_FEED_STRATEGY_EXPERIMENT, participant: user)
      end

      it "records a conversio for click", :aggregate_failures do
        handler.call
        expect(FieldTest::Event.last.field_test_membership.participant_id).to eq(user.id.to_s)
        expect(FieldTest::Event.last.name).to eq(goal)
        expect(FieldTest::Event.all.size).to be(1)
      end
    end
  end
end
