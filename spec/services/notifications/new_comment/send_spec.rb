require "rails_helper"

RSpec.describe Notifications::NewComment::Send, type: :service do
  let(:user)                 { create(:user) }
  let(:user2)                { create(:user) }
  let(:user3)                { create(:user) }
  let(:top_level_subscriber) { create(:user) }
  let(:organization)         { create(:organization) }
  let(:subforem)             { create(:subforem) }
  let(:article)              { create(:article, :with_notification_subscription, user_id: user.id, subforem_id: subforem.id) }
  let(:comment)              { create(:comment, commentable: article, user: user2) }
  let(:author_comment)       { create(:comment, commentable: article, user: user) }
  let!(:child_comment)       { create(:comment, commentable: article, parent: comment, user: user3) }

  it "creates users notifications" do
    expect do
      described_class.call(child_comment)
    end.to change(Notification, :count).by(2)
  end

  it "creates a correct user notification" do
    described_class.call(child_comment)

    notification = child_comment.notifications.last

    expect(notification.action).to be_nil
    expect(notification.subforem_id).to eq(subforem.id)
    expect(notification.json_data["user"]["id"]).to eq(child_comment.user.id)
    expect(notification.json_data["user"]["username"]).to eq(child_comment.user.username)
  end

  it "does not send if comment has negative score already" do
    prior_notification_size = Notification.all.size
    child_comment.update_column(:score, -1)
    described_class.call(child_comment)
    expect(Notification.all.size).to eq prior_notification_size
  end

  it "creates the correct comment data for the notification" do
    described_class.call(child_comment)

    notification = child_comment.notifications.last
    json_data = notification.json_data

    expect(json_data["comment"]["id"]).to eq(child_comment.id)
    expect(Time.zone.parse(json_data["comment"]["created_at"]).to_i).to eq(child_comment.created_at.to_i)
    expect(Time.zone.parse(json_data["comment"]["updated_at"]).to_i).to eq(child_comment.updated_at.to_i)
    expect(json_data["comment"]["ancestors"]).to be_present
    expect(json_data["comment"]["commentable"]).to be_present
    expect(json_data["comment"]["processed_html"]).to be_present
  end

  it "creates notifications for the article author and the parent comment author" do
    described_class.call(child_comment)
    child_comment.reload
    notified_user_ids = Notification.where(notifiable_type: "Comment", notifiable_id: child_comment.id).pluck(:user_id)
    expect(notified_user_ids.sort).to eq([user.id, user2.id].sort)
  end

  it "creates notifications for all subscribed users" do
    create(:notification_subscription, user: user3, notifiable: article)
    create(:notification_subscription, user: top_level_subscriber, notifiable: article, config: "top_level_comments")
    described_class.call(comment)
    notified_user_ids = Notification.where(notifiable_type: "Comment", notifiable_id: comment.id).pluck(:user_id)
    expect(notified_user_ids.sort).to eq([user.id, user3.id, top_level_subscriber.id].sort)
  end

  it "creates author comments notification" do
    create(:notification_subscription, user: user3, notifiable: article, config: "only_author_comments")
    described_class.call(author_comment)
    notified_user_ids = Notification.where(notifiable_type: "Comment",
                                           notifiable_id: author_comment.reload.id).pluck(:user_id)
    expect(notified_user_ids.sort).to eq([user3.id].sort)
  end

  it "doesn't create a notification for top-level-only subscribed users" do
    create(:notification_subscription, user: top_level_subscriber, notifiable: article, config: "top_level_comments")
    described_class.call(child_comment)
    notified_user_ids = Notification.where(notifiable_type: "Comment", notifiable_id: child_comment.id).pluck(:user_id)
    expect(notified_user_ids.sort).to eq([user.id, user2.id].sort)
  end

  it "doesn't create a notification for the author of the article if they are not subscribed" do
    article.notification_subscriptions.delete_all
    described_class.call(comment)
    expect(Notification.count).to eq 0
  end

  it "doesn't create a notification if the receive notification is false" do
    comment.update_column(:receive_notifications, false)
    described_class.call(child_comment)
    notified_user_ids = Notification.where(notifiable_type: "Comment", notifiable_id: child_comment.id).pluck(:user_id)
    expect(notified_user_ids).to eq([user.id].sort)
  end

  it "creates an organization notification" do
    article.update_column(:organization_id, organization.id)
    described_class.call(child_comment)
    expect(Notification.where(notifiable_type: "Comment", notifiable_id: child_comment.id,
                              organization_id: organization.id)).to be_any
  end

  it "properly filters users for sending mobile push notifications" do
    user.notification_setting.update(mobile_comment_notifications: true)
    user2.notification_setting.update(mobile_comment_notifications: true)
    user3.notification_setting.update(mobile_comment_notifications: true)
    allow(PushNotifications::Send).to receive(:call)

    described_class.call(comment)
    expect(PushNotifications::Send).to have_received(:call).with hash_including(
      user_ids: [author_comment.user_id],
    )
  end

  it "leaves existing user notifications untouched when the job is redelivered" do
    described_class.call(child_comment)
    existing = Notification.where(notifiable_type: "Comment", notifiable_id: child_comment.id, user_id: user.id).first
    original_created_at = 3.days.ago.change(usec: 0)
    existing.update_columns(created_at: original_created_at, json_data: { "stale" => true })

    expect do
      described_class.call(child_comment)
    end.not_to change(Notification, :count)

    existing.reload
    expect(existing.created_at).to eq(original_created_at)
    expect(existing.json_data).to eq({ "stale" => true })
  end

  it "schedules notification cleanup for recipients of the bulk insert" do
    allow(Notification).to receive(:schedule_cleanup_for)

    described_class.call(child_comment)

    expect(Notification).to have_received(:schedule_cleanup_for).with(user.id)
    expect(Notification).to have_received(:schedule_cleanup_for).with(user2.id)
  end

  it "does not schedule notification cleanup for conflict-skipped replays" do
    described_class.call(child_comment)
    allow(Notification).to receive(:schedule_cleanup_for)

    described_class.call(child_comment)

    expect(Notification).not_to have_received(:schedule_cleanup_for)
  end

  it "only notifies recipients who can still view the target content", :aggregate_failures do
    org_admin = create(:user)
    create(:organization_membership, user: org_admin, organization: organization, type_of_user: "admin")
    create(:notification_subscription, user: org_admin, notifiable: article)
    create(:notification_subscription, user: user3, notifiable: article)
    [user, org_admin, user3].each { |u| u.notification_setting.update(mobile_comment_notifications: true) }
    article.update_columns(published: false, organization_id: organization.id)
    allow(PushNotifications::Send).to receive(:call)

    described_class.call(comment)

    notified_user_ids = Notification.where(notifiable_type: "Comment", notifiable_id: comment.id,
                                           organization_id: nil).pluck(:user_id)
    expect(notified_user_ids).to contain_exactly(user.id, org_admin.id)
    expect(Notification.where(notifiable: comment, organization_id: organization.id)).to be_empty
    expect(PushNotifications::Send).to have_received(:call).with(
      hash_including(user_ids: contain_exactly(user.id, org_admin.id)),
    )
  end

  it "restricts notifications to admins when the article author is marked as spam", :aggregate_failures do
    admin = create(:user, :admin)
    create(:notification_subscription, user: admin, notifiable: article)
    create(:notification_subscription, user: user3, notifiable: article)
    user.add_role(:spam)
    article.update_column(:organization_id, organization.id)

    described_class.call(comment)

    notified_user_ids = Notification.where(notifiable_type: "Comment", notifiable_id: comment.id,
                                           organization_id: nil).pluck(:user_id)
    expect(notified_user_ids).to eq([admin.id])
    expect(Notification.where(notifiable: comment, organization_id: organization.id)).to be_empty
  end

  it "suppresses non-admin notifications when the comment is hidden", :aggregate_failures do
    admin = create(:user, :admin)
    create(:notification_subscription, user: admin, notifiable: article)
    create(:notification_subscription, user: user3, notifiable: article)
    comment.update_column(:hidden_by_commentable_user, true)
    article.update_column(:organization_id, organization.id)

    described_class.call(comment)

    notified_user_ids = Notification.where(notifiable_type: "Comment", notifiable_id: comment.id,
                                           organization_id: nil).pluck(:user_id)
    expect(notified_user_ids).to eq([admin.id])
    expect(Notification.where(notifiable: comment, organization_id: organization.id)).to be_empty
  end

  context "when running under UTC with ForemNative bulk upsert" do
    around do |example|
      Time.use_zone("UTC") { example.run }
    end

    it "persists identical json_data via native bulk SQL and legacy Notification.create", :aggregate_failures do
      allow(Notifications).to receive(:comment_bulk_upsert_sql).and_call_original
      described_class.call(child_comment)
      expect(Notifications).to have_received(:comment_bulk_upsert_sql)

      native_json = Notification.find_by!(notifiable: child_comment, user_id: user.id).json_data

      Notification.delete_all
      allow(Notifications).to receive(:comment_bulk_upsert_sql).and_return(nil)
      described_class.call(child_comment)

      legacy_json = Notification.find_by!(notifiable: child_comment, user_id: user.id).json_data
      expect(native_json).to eq(legacy_json)
    end

    it "recovers when a concurrently deleted recipient triggers a foreign key error", :aggregate_failures do
      missing_user_id = User.maximum(:id).to_i + 99_999
      sender = described_class.new(child_comment)
      allow(sender).to receive(:subscribed_notification_user_ids).and_return([user.id, missing_user_id])

      expect { sender.call }.not_to raise_error
      notified_ids = Notification.where(notifiable: child_comment).pluck(:user_id)
      expect(notified_ids).to contain_exactly(user.id, user2.id)
    end

    it "filters out ineligible recipients before bulk upsert when content is unpublished", :aggregate_failures do
      create(:notification_subscription, user: user3, notifiable: article)
      article.update_column(:published, false)
      allow(Notifications).to receive(:comment_bulk_upsert_sql).and_call_original

      described_class.call(comment)

      expect(Notifications).to have_received(:comment_bulk_upsert_sql).with(
        hash_including(user_ids: [user.id]),
      )
      notified_ids = Notification.where(notifiable: comment).pluck(:user_id)
      expect(notified_ids).to eq([user.id])
    end
  end
end
