require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.shared_examples "mentionable" do
  let(:mention) { create(:mention, mentionable: mentionable, user: user) }

  it "creates a mention notification" do
    expect do
      described_class.call(mention)
    end.to change(Notification, :count).by(1)
  end

  it "creates a correct mention notification", :aggregate_failures do
    notification = described_class.call(mention)
    mentionable_type = mentionable.class.to_s.downcase
    expect(notification.user_id).to eq(user.id)
    expect(notification.notifiable).to eq(mention)
    expect(notification.json_data[mentionable_type]["path"]).to eq(mentionable.path)
  end

  it "sends from proper mentioner" do
    notification = described_class.call(mention)
    expect(notification.json_data["user"]["id"]).to eq(mentionable.user_id)
  end
end

RSpec.describe Notifications::NewMention::Send, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:article_author, refind: true) { create(:user, :without_profile) }
  let_it_be(:comment_author, refind: true) { create(:user, :without_profile) }
  let_it_be(:mascot_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:subforem, refind: true) { create(:subforem) }
  let_it_be(:article, refind: true) do
    create(:article, user: article_author, subforem: subforem, with_main_image: false)
  end
  let_it_be(:mention, refind: true) { create(:mention, mentionable: article, user: user) }

  it "creates users notifications" do
    expect do
      described_class.call(mention)
    end.to change(Notification, :count).by(1)
  end

  it "creates a correct user notification" do
    described_class.call(mention)

    notification = Notification.last

    expect(notification.notifiable_type).to eq("Mention")
    expect(notification.notifiable_id).to eq(mention.id)
    expect(notification.user_id).to eq(mention.user.id)
    expect(notification.action).to be_nil
    expect(notification.subforem_id).to eq(article.subforem_id)
    expect(notification.json_data["user"]["id"]).to eq(article.user.id)
    expect(notification.json_data["user"]["username"]).to eq(article.user.username)
  end

  it "creates a mobile notification with name of the mentionable author" do
    user.notification_setting.update(mobile_mention_notifications: true)
    allow(PushNotifications::Send).to receive(:call)
    allow(I18n).to receive(:t).with("services.notifications.new_mention.new")
    allow(I18n).to receive(:l)
    allow(I18n).to receive(:t).with("views.notifications.mention.article_mobile",
                                    user: mention.mentionable.user.username,
                                    title: anything).and_call_original

    described_class.call(mention)
    expect(PushNotifications::Send).to have_received(:call)
    expect(I18n).to have_received(:t).twice
  end

  it "does not send if the article has negative score already" do
    prior_notification_size = Notification.all.size
    article.update_column(:score, -1)
    described_class.call(mention)
    expect(Notification.all.size).to eq prior_notification_size
  end

  it "does not raise or send when the mentionable has been deleted" do
    user.notification_setting.update!(mobile_mention_notifications: true)
    comment = create(:comment, user: comment_author, commentable: article)
    comment_mention = create(:mention, mentionable: comment, user: user)
    Comment.where(id: comment.id).delete_all
    allow(PushNotifications::Send).to receive(:call)

    expect { described_class.call(comment_mention.reload) }.not_to change(Notification, :count)
    expect(PushNotifications::Send).not_to have_received(:call)
  end

  it "still sends when the mentionable has a nil score" do
    article.update_column(:score, nil)

    expect { described_class.call(mention.reload) }.to change(Notification, :count).by(1)
  end

  it "does not send if the mentionable has an active mascot vomit reaction even before score recalculation" do
    allow(Settings::General).to receive(:mascot_user_id).and_return(mascot_user.id)
    comment = create(:comment, user: comment_author, commentable: article)
    comment_mention = create(:mention, mentionable: comment, user: user)
    create(:reaction, user: mascot_user, reactable: comment, category: "vomit", status: "valid")

    expect(comment.reload.score).to be >= 0
    expect { described_class.call(comment_mention) }.not_to change(Notification, :count)
  end

  it "still sends if the mascot vomit reaction was marked invalid by an admin" do
    allow(Settings::General).to receive(:mascot_user_id).and_return(mascot_user.id)
    comment = create(:comment, user: comment_author, commentable: article)
    comment_mention = create(:mention, mentionable: comment, user: user)
    create(:reaction, user: mascot_user, reactable: comment, category: "vomit", status: "invalid")

    expect { described_class.call(comment_mention) }.to change(Notification, :count).by(1)
  end

  it "doesn't create a mobile notification if the mobile receive notification is false" do
    user.notification_setting.update(mobile_mention_notifications: false)
    allow(PushNotifications::Send).to receive(:call)

    described_class.call(mention)
    expect(PushNotifications::Send).not_to have_received(:call)
  end

  context "when running under UTC with ForemNative" do
    around do |example|
      Time.use_zone("UTC") { example.run }
    end

    it "persists identical json_data via native SQL and legacy Notification.create for article and comment mentions",
       :aggregate_failures do
      allow(Notifications).to receive(:mention_insert_sql).and_call_original
      described_class.call(mention)
      expect(Notifications).to have_received(:mention_insert_sql)
      native_article_json = Notification.find_by!(notifiable: mention, user_id: user.id).json_data

      Notification.delete_all
      allow(Notifications).to receive(:mention_insert_sql).and_return(nil)
      described_class.call(mention)
      legacy_article_json = Notification.find_by!(notifiable: mention, user_id: user.id).json_data
      expect(native_article_json).to eq(legacy_article_json)

      comment = create(:comment, commentable: article, user: comment_author,
                                 body_markdown: "Hello @#{user.username} & **friends**!")
      comment_mention = create(:mention, mentionable: comment, user: user)
      allow(Notifications).to receive(:mention_insert_sql).and_call_original
      described_class.call(comment_mention)
      native_comment_json = Notification.find_by!(notifiable: comment_mention, user_id: user.id).json_data

      Notification.delete_all
      allow(Notifications).to receive(:mention_insert_sql).and_return(nil)
      described_class.call(comment_mention)
      legacy_comment_json = Notification.find_by!(notifiable: comment_mention, user_id: user.id).json_data
      expect(native_comment_json).to eq(legacy_comment_json)
    end

    it "sends identical plain-text mobile push body via ForemNative.full_sanitize and strip_tags fallback",
       :aggregate_failures do
      user.notification_setting.update!(mobile_mention_notifications: true)
      article.update_column(:processed_html, '<p>Hey <a href="/u">@dev</a> &amp; <b>team</b>!</p>')
      bodies = []
      allow(PushNotifications::Send).to receive(:call) { |**kwargs| bodies << kwargs[:body] }

      described_class.call(mention)

      Notification.delete_all
      allow(ForemNative).to receive(:full_sanitize).and_return(nil)
      described_class.call(mention)

      expect(bodies.size).to eq(2)
      expect(bodies.first).to eq(bodies.second)
      expect(bodies.first).to include("Hey @dev &amp; team!")
    end
  end
end
