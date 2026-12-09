require "rails_helper"

RSpec.describe NotificationSubscription do
  subject(:subscription) { notification_subscription }

  let(:user) { build(:user) }
  let(:article) { build(:article, user: user) }
  let(:notification_subscription) { build(:notification_subscription, user: user, notifiable: article) }

  it { is_expected.to belong_to(:notifiable) }
  it { is_expected.to belong_to(:user) }

  it "validates config" do
    expect(subscription).to(
      validate_inclusion_of(:config)
        .in_array(%w[all_comments top_level_comments only_author_comments]),
    )
  end

  it { is_expected.to validate_presence_of(:config) }
  it { is_expected.to validate_presence_of(:notifiable_type) }
  it { is_expected.to validate_uniqueness_of(:user_id).scoped_to(%i[notifiable_type notifiable_id]) }

  describe "#notifiable_type" do
    it "is valid if equals to Article" do
      notification_subscription.notifiable_type = "Article"

      expect(notification_subscription).to be_valid
    end

    it "is valid if equals to Comment" do
      comment = create(:comment)
      notification_subscription.notifiable_id = comment.id
      notification_subscription.notifiable_type = "Comment"

      expect(notification_subscription).to be_valid
    end

    it "is is invalid with Podcast" do
      podcast = create(:podcast)
      notification_subscription.notifiable_id = podcast.id
      notification_subscription.notifiable_type = "Podcast"

      expect(notification_subscription).not_to be_valid
    end
  end

  describe ".for_notifiable" do
    before do
      subscription.save!
    end

    it "can find subscription if given a notifiable object" do
      results = described_class.for_notifiable(subscription.notifiable)
      expect(results).to contain_exactly(subscription)
    end

    it "can find subscription if given id & type" do
      bad_results1 = described_class.for_notifiable(notifiable_type: "Article")
      expect(bad_results1).to eq([])

      bad_results2 = described_class.for_notifiable(notifiable_id: article.id)
      expect(bad_results2).to eq([])

      results = described_class.for_notifiable(notifiable_type: "Article", notifiable_id: article.id)
      expect(results).to contain_exactly(subscription)
    end
  end

  it "update_notification_subscriptions calls UpdateWorker later" do
    allow(NotificationSubscriptions::UpdateWorker).to \
      receive(:perform_async)

    notifiable = build(:article, id: 123)

    described_class.update_notification_subscriptions(notifiable)

    expect(NotificationSubscriptions::UpdateWorker).to \
      have_received(:perform_async)
      .with(123, "Article")
  end

  describe "database indexes" do
    it "has a covering index for user_id id-sum lookups" do
      index = described_class.connection.indexes(:notification_subscriptions)
        .detect { |idx| idx.name == "index_notification_subscriptions_on_user_id_and_id" }

      expect(index).to have_attributes(columns: %w[user_id id])
    end
  end

  describe ".normalize_notifiable_type" do
    it "normalizes allowed types and rejects others", :aggregate_failures do
      expect(described_class.normalize_notifiable_type("article")).to eq("Article")
      expect(described_class.normalize_notifiable_type("Comment")).to eq("Comment")
      expect(described_class.normalize_notifiable_type("User")).to be_nil
      expect(described_class.normalize_notifiable_type(nil)).to be_nil
    end
  end

  describe ".notifiable_visible_to?" do
    it "handles nil co_author_ids safely on unpublished articles", :aggregate_failures do
      author = create(:user)
      reader = create(:user)
      draft = create(:article, user: author, published: false)
      draft.update_column(:co_author_ids, nil)

      expect(described_class.notifiable_visible_to?(draft, reader)).to be(false)
      expect(described_class.notifiable_visible_to?(draft, author)).to be(true)
    end

    it "allows low-score comments with children when the parent article is visible" do
      author = create(:user)
      reader = create(:user)
      published_article = create(:article, user: author, published: true)
      low_score = create(:comment, user: author, commentable: published_article, score: Comment::HIDE_THRESHOLD - 1)
      create(:comment, user: author, commentable: published_article, parent: low_score)

      expect(described_class.notifiable_visible_to?(low_score, reader)).to be(true)
    end
  end
end
