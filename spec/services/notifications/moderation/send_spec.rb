require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Notifications::Moderation::Send, type: :service do
  let_it_be(:staff_account, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user_id: user.id, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, user: user, commentable: article) }
  let_it_be(:eligible_moderator, refind: true) do
    last_moderation_time = Time.zone.now - Notifications::Moderation::MODERATORS_AVAILABILITY_DELAY - 1.week
    create(:user, :trusted, :without_profile,
           profile_image: nil,
           last_reacted_at: 2.days.ago,
           last_moderation_notification: last_moderation_time).tap do |u|
      u.notification_setting.update!(mod_roundrobin_notifications: true)
    end
  end
  let(:selected_moderators) { Users::SelectModeratorsQuery.call }
  let(:moderator) { selected_moderators.first }

  before do
    allow(User).to receive(:staff_account).and_return(staff_account)
  end

  context "when notifying on comments" do
    it "calls comment_data since parameter is a comment" do
      allow(Notifications).to receive(:comment_data)
      described_class.call(moderator, comment)
      expect(Notifications).to have_received(:comment_data)
    end

    it "checks whether Notification is inserted on DB" do
      expect do
        described_class.call(moderator, comment)
      end.to change(Notification, :count).by(1)
    end

    it "checks whether created Notification is valid", :aggregate_failures do
      notification = described_class.call(moderator, comment)
      expect(notification).to be_a Notification
      expect(notification.action).to eq "Moderation"
      expect(notification.notifiable_type).to eq "Comment"
      expect(notification.user_id).to eq moderator.id
      expect(notification.notifiable_id).to eq comment.id
    end

    it "checks that moderator last notification time updates" do
      expect do
        described_class.call(moderator, comment)
      end.to change(moderator, :last_moderation_notification)
    end

    it "does not create a notification if the moderator is the comment's author" do
      comment = create(:comment, user: moderator, commentable: article)

      expect do
        described_class.call(moderator, comment)
      end.not_to change(Notification, :count)
    end

    it "includes all needed user data in the notification" do
      notification = described_class.call(moderator, comment)

      expect(notification.json_data["user"]["id"]).to eq(staff_account.id)
      expect(notification.json_data["comment_user"]["id"]).to eq(comment.user.id)
    end

    context "when the comment's author is limited" do
      before { user.add_role(:limited) }

      it "does not create a notification" do
        expect { described_class.call(moderator, comment) }.not_to change(Notification, :count)
      end
    end
  end

  context "when notifying on articles" do
    it "calls article_data since parameter is an article" do
      allow(Notifications).to receive(:article_data)
      described_class.call(moderator, article)
      expect(Notifications).to have_received(:article_data)
    end

    it "checks whether Notification is inserted on DB" do
      expect do
        described_class.call(moderator, article)
      end.to change(Notification, :count).by(1)
    end

    it "checks whether created Notification is valid", :aggregate_failures do
      notification = described_class.call(moderator, article)
      expect(notification).to be_a Notification
      expect(notification.action).to eq "Moderation"
      expect(notification.notifiable_type).to eq "Article"
      expect(notification.user_id).to eq moderator.id
      expect(notification.notifiable_id).to eq article.id
    end

    it "checks that moderator last notification time updates" do
      expect do
        described_class.call(moderator, article)
      end.to change(moderator, :last_moderation_notification)
    end

    it "does not create a notification if the moderator is the article's author" do
      article = create(:article, user: moderator, with_tags: false, with_main_image: false)

      expect do
        described_class.call(moderator, article)
      end.not_to change(Notification, :count)
    end

    it "includes all needed user data in the notification" do
      notification = described_class.call(moderator, article)

      expect(notification.json_data["user"]["id"]).to eq(staff_account.id)
      expect(notification.json_data["article_user"]["id"]).to eq(article.user.id)
    end

    context "when the article's author is limited" do
      before { user.add_role(:limited) }

      it "does not create a notification" do
        expect { described_class.call(moderator, article) }.not_to change(Notification, :count)
      end
    end
  end
end
