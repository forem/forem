require "rails_helper"

RSpec.describe NotificationSubscriptions::Subscribe, type: :service do
  let(:current_user) { create(:user) }
  let(:another_user) { create(:user) }
  let(:article) { create(:article, user: current_user) }
  let!(:comment) { create(:comment, user_id: current_user.id, commentable: article) }
  let!(:comment_two) { create(:comment, user_id: another_user.id, commentable: article, parent_id: comment.id) }

  context "when subscribing to a comment" do
    it "creates a notification subscription for the comment" do
      expect do
        described_class.call(current_user, comment_id: comment_two.id)
      end.to change(NotificationSubscription, :count).by(1)

      subscription = NotificationSubscription.last
      expect(subscription.user).to eq(current_user)
      expect(subscription.notifiable).to eq(comment_two)
      expect(subscription.config).to eq("all_comments")
      expect(subscription.notifiable_type).to eq("Comment")
    end
  end

  context "when subscribing to an article" do
    it "creates a notification subscription for the article" do
      expect do
        described_class.call(current_user, article_id: article.id)
      end.to change(NotificationSubscription, :count).by(1)

      subscription = NotificationSubscription.last
      expect(subscription.user).to eq(current_user)
      expect(subscription.notifiable).to eq(article)
      expect(subscription.config).to eq("all_comments")
      expect(subscription.notifiable_type).to eq("Article")
    end

    it "can override subscription config (if valid)" do
      described_class.call(current_user, article_id: article.id, config: "top_level_comments")

      subscription = NotificationSubscription.last
      expect(subscription.config).to eq("top_level_comments")
    end

    it "cannot override subscription config (if invalid)" do
      result = described_class.call(current_user, article_id: article.id, config: "blerg_blurg")

      expect(result).to eq({ errors: "Config is not included in the list" })
    end
  end

  context "when subscribing to a top-level comment" do
    let(:top_level_comment) { create(:comment, parent_id: comment.id) }

    it "creates a notification subscription for the top-level comment" do
      expect do
        described_class.call(current_user, comment_id: top_level_comment.id)
      end.to change(NotificationSubscription, :count).by(1)

      subscription = NotificationSubscription.last
      expect(subscription.user).to eq(current_user)
      expect(subscription.notifiable).to eq(top_level_comment)
      expect(subscription.config).to eq("all_comments")
      expect(subscription.notifiable_type).to eq("Comment")
    end
  end

  # Subscription requires a unique user-id per notifiable-id, but client-side
  # wants this to be idempotent-ish, so...
  context "when already subscribed" do
    let!(:existing_subscription) do
      create(:notification_subscription, user: current_user, notifiable: article)
    end

    it "returns the existing subscription without creating anything new" do
      result = nil # needs to exist before the block or Ruby won't set it
      expect do
        result = described_class.call(current_user, article_id: article.id)
      end.not_to change(NotificationSubscription, :count)

      expect(result).to eq({ updated: true, subscription: existing_subscription })
    end
  end

  context "when parameters are missing" do
    it "does not create a notification subscription" do
      expect do
        expect do
          described_class.call(current_user)
        end.to raise_error(ArgumentError)
      end.not_to change(NotificationSubscription, :count)
    end
  end

  context "when the target record is not visible to the user" do
    it "raises RecordNotFound for another user's unpublished article" do
      draft = create(:article, user: another_user, published: false)

      expect do
        described_class.call(current_user, article_id: draft.id)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "allows the author to subscribe to their own unpublished article" do
      draft = create(:article, user: current_user, published: false)

      expect do
        described_class.call(current_user, article_id: draft.id)
      end.to change(NotificationSubscription, :count).by(1)
    end

    it "raises RecordNotFound for a deleted comment belonging to another user" do
      deleted_comment = create(:comment, user: another_user, commentable: article, deleted: true)

      expect do
        described_class.call(current_user, comment_id: deleted_comment.id)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "raises RecordNotFound for a hidden comment belonging to another user" do
      hidden_comment = create(:comment, user: another_user, commentable: article, hidden_by_commentable_user: true)

      expect do
        described_class.call(current_user, comment_id: hidden_comment.id)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "raises RecordNotFound for a low-score leaf comment belonging to another user" do
      low_score = create(:comment, user: another_user, commentable: article, score: Comment::HIDE_THRESHOLD - 1)

      expect do
        described_class.call(current_user, comment_id: low_score.id)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "raises RecordNotFound for another user's scheduled article" do
      scheduled = create(:article, user: another_user, published: true, published_at: 1.hour.from_now)

      expect do
        described_class.call(current_user, article_id: scheduled.id)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "raises RecordNotFound for an article by a spam author" do
      another_user.add_role(:spam)
      spam_article = create(:article, user: another_user, published: true)

      expect do
        described_class.call(current_user, article_id: spam_article.id)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "raises RecordNotFound for a comment on an unreachable podcast episode" do
      episode = create(:podcast_episode, reachable: false)
      episode_comment = create(:comment, user: another_user, commentable: episode)

      expect do
        described_class.call(current_user, comment_id: episode_comment.id)
      end.to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
