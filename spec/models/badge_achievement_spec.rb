require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe BadgeAchievement do
  let_it_be(:badge_with_credits) do
    RequestStore.clear!
    create(:badge, credits_awarded: 10)
  end
  let_it_be(:badge) { create(:badge, credits_awarded: 0) }
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil, reputation_modifier: 1.0) }
  let(:achievement) { create(:badge_achievement, user: user, badge: badge) }
  let(:credits_achievement) { create(:badge_achievement, user: user, badge: badge_with_credits) }

  describe "validations" do
    describe "builtin validations" do
      subject { achievement }

      it { is_expected.to belong_to(:user) }
      it { is_expected.to belong_to(:badge) }
      it { is_expected.to belong_to(:rewarder).class_name("User").optional }
      it { is_expected.to validate_uniqueness_of(:badge_id).scoped_to(:user_id) }
    end
  end

  it "turns rewarding_context_message_markdown into rewarding_context_message HTML" do
    expect(achievement.rewarding_context_message).to include("</a>")
  end

  it "doesn't award credits if credits_awarded is zero" do
    expect(achievement.user.credits.size).to eq(0)
  end

  it "awards credits after create if credits_awarded exist" do
    expect(credits_achievement.user.credits.size).to eq(10)
  end

  it "calculates user score after create" do
    allow(user).to receive(:calculate_score)
    create(:badge_achievement, user: user, badge: badge)
    expect(user).to have_received(:calculate_score)
  end

  it "notifies recipients after commit" do
    achievement
    allow(Notification).to receive(:send_new_badge_achievement_notification)
    achievement.run_callbacks(:commit)
    expect(Notification).to have_received(:send_new_badge_achievement_notification).with(achievement)
  end

  describe "cache busting" do
    it "enqueues Users::BustCacheWorker on create" do
      sidekiq_assert_enqueued_with(job: Users::BustCacheWorker, args: [user.id]) do
        create(:badge_achievement, user: user, badge: badge)
      end
    end

    it "enqueues Users::BustCacheWorker on destroy" do
      badge_achievement = create(:badge_achievement, user: user, badge: badge)
      sidekiq_assert_enqueued_with(job: Users::BustCacheWorker, args: [user.id]) do
        badge_achievement.destroy
      end
    end
  end

  describe "Top 7 badge reputation modifier callback" do
    let_it_be(:top_seven_badge) { create(:badge, title: "Top 7") }

    before { allow(Rails.logger).to receive(:info) }

    context "when the recipient has positive and negative reactions on recent and old articles" do
      let(:article) { create(:article, user: user, created_at: 3.days.ago) }
      let(:positive_reactor1) { create(:user, reputation_modifier: 1.0) }
      # Starts at 3.0 so the 1.5x multiplier is capped at 4.0
      let(:positive_reactor2) { create(:user, reputation_modifier: 3.0) }
      let(:negative_reactor) { create(:user, :trusted, reputation_modifier: 1.0) }
      let(:old_reactor) { create(:user, reputation_modifier: 1.0) }

      before do
        create(:reaction, user: positive_reactor1, reactable: article, category: "like")
        create(:reaction, user: positive_reactor2, reactable: article, category: "unicorn")
        create(:reaction, user: positive_reactor1, reactable: article, category: "fire")
        create(:vomit_reaction, user: negative_reactor, reactable: article)

        old_article = create(:article, user: user, created_at: 2.weeks.ago)
        create(:reaction, user: old_reactor, reactable: old_article, category: "like")
      end

      it "doubles the recipient, multiplies only recent positive reactors by 1.5 (capped at 4.0), and logs",
         :aggregate_failures do
        expect do
          create(:badge_achievement, user: user, badge: top_seven_badge)
        end.to change { user.reload.reputation_modifier }.from(1.0).to(2.0)
          .and change { positive_reactor1.reload.reputation_modifier }.from(1.0).to(1.5)
          .and change { positive_reactor2.reload.reputation_modifier }.from(3.0).to(4.0)
          .and not_change { negative_reactor.reload.reputation_modifier }
          .and(not_change { old_reactor.reload.reputation_modifier })

        expect(Rails.logger).to have_received(:info).with(
          "Applied reputation modifier changes for Top 7 badge recipient: #{user.username}",
        )
        expect(Rails.logger).to have_received(:info).with(
          "Updated 2 positive reactors' reputation modifiers",
        )
      end
    end

    # Also covers the "no positive reactions" case: the recipient has neither articles nor reactions.
    context "when user has no articles or positive reactions" do
      it "still doubles the badge recipient's reputation modifier and logs zero positive reactors",
         :aggregate_failures do
        expect do
          create(:badge_achievement, user: user, badge: top_seven_badge)
        end.to change { user.reload.reputation_modifier }.from(1.0).to(2.0)

        expect(Rails.logger).to have_received(:info).with(
          "Updated 0 positive reactors' reputation modifiers",
        )
      end

      it "caps the badge recipient's reputation modifier at 4.0" do
        user.update!(reputation_modifier: 3.0)

        expect do
          create(:badge_achievement, user: user, badge: top_seven_badge)
        end.to change { user.reload.reputation_modifier }.from(3.0).to(4.0)
      end

      it "still doubles the recipient and logs zero positive reactors when a recent article has no reactions",
         :aggregate_failures do
        create(:article, user: user, created_at: 3.days.ago, with_tags: false, with_main_image: false)

        expect do
          create(:badge_achievement, user: user, badge: top_seven_badge)
        end.to change { user.reload.reputation_modifier }.from(1.0).to(2.0)

        expect(Rails.logger).to have_received(:info).with("Updated 0 positive reactors' reputation modifiers")
      end
    end

    context "when creating a non-Top 7 badge achievement" do
      it "does not change reputation modifiers or log reputation modifier changes", :aggregate_failures do
        expect do
          create(:badge_achievement, user: user, badge: badge)
        end.not_to change { user.reload.reputation_modifier }

        expect(Rails.logger).not_to have_received(:info).with(
          /Applied reputation modifier changes for Top 7 badge recipient/,
        )
      end
    end

    context "when reputation modifier is already at maximum" do
      let(:user_at_max) { create(:user, reputation_modifier: 4.0) }
      let(:reactor_at_max) { create(:user, reputation_modifier: 4.0) }

      before do
        article_at_max = create(:article, user: user_at_max, created_at: 3.days.ago)
        create(:reaction, user: reactor_at_max, reactable: article_at_max, category: "like")
      end

      it "does not change the recipient or reactor reputation modifiers" do
        expect do
          create(:badge_achievement, user: user_at_max, badge: top_seven_badge)
        end.to not_change { user_at_max.reload.reputation_modifier }
          .and(not_change { reactor_at_max.reload.reputation_modifier })
      end
    end
  end

  describe "#send_email_notification" do
    it "does not raise when user has no notification_setting" do
      user.notification_setting.delete
      user.reload

      expect do
        create(:badge_achievement, user: user, badge: badge)
      end.not_to raise_error
    end
  end

  describe "database indexes" do
    it "has a covering index for ordered user badge_achievements lookups" do
      index = described_class.connection.indexes(:badge_achievements)
        .detect { |idx| idx.name == "index_badge_achievements_on_user_id_id_desc_and_badge_id" }

      expect(index).to have_attributes(columns: %w[user_id id badge_id], orders: { "id" => :desc })
    end
  end
end
