require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Badges::AwardTopSeven, type: :service do
  let_it_be(:badge) do
    RequestStore.clear!
    create(:badge, title: "Top 7")
  end
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil, reputation_modifier: 1.0) }
  let_it_be(:other_user, refind: true) { create(:user, :without_profile, profile_image: nil, reputation_modifier: 1.5) }

  describe ".call" do
    context "when awarding badges" do
      it "awards top seven badges and creates achievements for the given usernames", :aggregate_failures do
        expect do
          described_class.call([user.username, other_user.username])
        end.to change(BadgeAchievement, :count).by(2)
          .and change { user.reload.reputation_modifier }.from(1.0).to(2.0)
          .and change { other_user.reload.reputation_modifier }.from(1.5).to(3.0)

        expect(BadgeAchievement.where(user: user, badge: badge)).to exist
        expect(BadgeAchievement.where(user: other_user, badge: badge)).to exist
      end
    end

    # Detailed Top 7 reputation modifier edge cases (4.0 caps, negative reactions,
    # 1-week window, zero-reaction / no-article recipients, and logging) are covered
    # directly in spec/models/badge_achievement_spec.rb.
    context "when awarding multiple recipients with recent reactions" do
      let_it_be(:reactor1, refind: true) { create(:user, :without_profile, profile_image: nil) }
      let_it_be(:reactor2, refind: true) { create(:user, :without_profile, profile_image: nil) }
      let_it_be(:negative_reactor, refind: true) { create(:user, :trusted, :without_profile, profile_image: nil) }

      before_all do
        first_article = create(:article, user: user, created_at: 3.days.ago, with_tags: false, with_main_image: false)
        second_article = create(:article, user: other_user, created_at: 3.days.ago, with_tags: false,
                                          with_main_image: false)
        create(:reaction, user: reactor1, reactable: first_article, category: "like")
        create(:reaction, user: reactor2, reactable: second_article, category: "unicorn")
        create(:vomit_reaction, user: negative_reactor, reactable: first_article)
      end

      it "handles multiple badge recipients and their reactors independently", :aggregate_failures do
        allow(Rails.logger).to receive(:info)

        expect do
          described_class.call([user.username, other_user.username])
        end.to change { user.reload.reputation_modifier }.from(1.0).to(2.0)
          .and change { other_user.reload.reputation_modifier }.from(1.5).to(3.0)
          .and change { reactor1.reload.reputation_modifier }.from(1.0).to(1.5)
          .and change { reactor2.reload.reputation_modifier }.from(1.0).to(1.5)
          .and(not_change { negative_reactor.reload.reputation_modifier })

        expect(Rails.logger).to have_received(:info).with(
          "Applied reputation modifier changes for Top 7 badge recipient: #{user.username}",
        )
        expect(Rails.logger).to have_received(:info).with(
          "Applied reputation modifier changes for Top 7 badge recipient: #{other_user.username}",
        )
      end
    end

    context "when using custom message markdown" do
      let(:custom_message) { "Custom congratulations message!" }

      it "uses the custom message" do
        allow(Badges::Award).to receive(:call)

        described_class.call([user.username], custom_message)

        expect(Badges::Award).to have_received(:call).with(
          contain_exactly(user), described_class::BADGE_SLUG, custom_message
        )
      end
    end
  end

  describe ".default_message_markdown" do
    it "returns the default message" do
      expect(described_class.default_message_markdown).to eq(
        I18n.t("services.badges.congrats", community: Settings::Community.community_name),
      )
    end
  end
end
