require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe NotificationSubscription do
  subject(:subscription) { notification_subscription }

  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:reader, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: user, with_tags: false, with_main_image: false) }
  let_it_be(:comment, refind: true) { create(:comment, user: user, commentable: article) }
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
      notification_subscription.notifiable = comment

      expect(notification_subscription).to be_valid
    end

    it "is is invalid with Podcast" do
      notification_subscription.notifiable = Podcast.new

      expect(notification_subscription).not_to be_valid
      expect(notification_subscription.errors[:notifiable_type]).to be_present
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
    it "enforces article visibility for drafts, collaborators, scheduled posts, and spam authors",
       :aggregate_failures do
      article.assign_attributes(published: false, co_author_ids: nil)
      expect(described_class.notifiable_visible_to?(article, reader)).to be(false)
      expect(described_class.notifiable_visible_to?(article, nil)).to be(false)
      expect(described_class.notifiable_visible_to?(article, user)).to be(true)
      article.co_author_ids = [reader.id]
      expect(described_class.notifiable_visible_to?(article, reader)).to be(true)
      organization = create(:organization)
      create(:organization_membership, user: reader, organization: organization, type_of_user: "admin")
      article.assign_attributes(co_author_ids: [], organization_id: organization.id)
      expect(described_class.notifiable_visible_to?(article, reader)).to be(true)
      expect(described_class.notifiable_visible_to?(article, reader, org_admin_ids: Set.new)).to be(false)
      article.assign_attributes(published: true, published_at: 1.hour.from_now, organization_id: nil)
      expect(described_class.notifiable_visible_to?(article, reader)).to be(false)
      expect(described_class.notifiable_visible_to?(article, user)).to be(true)
      article.published_at = 1.hour.ago
      user.add_role(:spam)
      expect(described_class.notifiable_visible_to?(article, reader)).to be(false)
      reader.add_role(:admin)
      expect(described_class.notifiable_visible_to?(article, reader)).to be(true)
    end

    it "enforces comment visibility and .find_visible_notifiable! lookups", :aggregate_failures do
      expect(described_class.notifiable_visible_to?(comment, reader)).to be(true)
      comment.deleted = true
      expect(described_class.notifiable_visible_to?(comment, reader)).to be(false)
      expect(described_class.notifiable_visible_to?(comment, user)).to be(true)
      comment.assign_attributes(deleted: false, hidden_by_commentable_user: true)
      expect(described_class.notifiable_visible_to?(comment, reader)).to be(false)
      expect(described_class.notifiable_visible_to?(comment, user)).to be(true)
      comment.assign_attributes(hidden_by_commentable_user: false, score: Comment::HIDE_THRESHOLD - 1)
      expect(described_class.notifiable_visible_to?(comment, reader)).to be(false)
      create(:comment, user: user, commentable: article, parent: comment)
      expect(described_class.notifiable_visible_to?(comment, reader)).to be(true)
      [[false, true, false], [true, false, false], [true, true, true]].each do |reachable, published, expected|
        episode = PodcastEpisode.new(reachable: reachable, podcast: Podcast.new(published: published))
        expect(described_class.notifiable_visible_to?(Comment.new(user_id: user.id, commentable: episode), reader))
          .to be(expected)
      end
      expect(described_class.notifiable_visible_to?(user, reader)).to be(false)
      lookup = lambda do |viewer, type, id|
        described_class.find_visible_notifiable!(viewer, notifiable_type: type, notifiable_id: id)
      end
      expect(lookup.call(reader, "article", article.id)).to eq(article)
      expect(lookup.call(reader, "Comment", comment.id)).to eq(comment)
      comment.update_columns(deleted: true)
      expect { lookup.call(reader, "Comment", comment.id) }.to raise_error(ActiveRecord::RecordNotFound)
      expect { lookup.call(reader, "User", user.id) }.to raise_error(ActiveRecord::RecordNotFound)
      article.update_columns(published: false)
      expect { lookup.call(reader, "Article", article.id) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(lookup.call(user, "Article", article.id)).to eq(article)
    end
  end
end
