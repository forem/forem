require "rails_helper"

RSpec.describe Broadcasts::WelcomeNotification::Generator, type: :service do
  let(:mascot_account)  { build_stubbed(:user, :without_profile, profile_image: nil) }
  let(:staff_account)   { create(:user, :without_profile, profile_image: nil) }
  let(:welcome_thread) do
    create(:article, user: staff_account, published: true, tags: "welcome", with_main_image: false)
  end

  # welcome_broadcast is explicitly not readonly so that we can test against an inactive broadcast
  let(:welcome_broadcast)          { create(:welcome_broadcast) }
  let(:twitter_connect_broadcast)  { create(:twitter_connect_broadcast) }
  let(:github_connect_broadcast)   { create(:github_connect_broadcast) }
  let(:facebook_connect_broadcast) { create(:facebook_connect_broadcast) }
  let(:apple_connect_broadcast)    { create(:apple_connect_broadcast) }
  let(:forem_connect_broadcast)    { create(:forem_connect_broadcast) }
  let(:google_oauth2_connect_broadcast) { create(:google_oauth2_connect_broadcast) }
  let(:mlh_connect_broadcast)      { create(:mlh_connect_broadcast) }
  let(:customize_feed_broadcast)   { create(:customize_feed_broadcast) }
  let(:discuss_and_ask_broadcast)  { create(:discuss_and_ask_broadcast) }
  let(:customize_ux_broadcast)     { create(:customize_ux_broadcast) }
  let(:download_app_broadcast)     { create(:download_app_broadcast) }

  before do
    allow(Notification).to receive(:send_welcome_notification).and_call_original
    allow(User).to receive(:mascot_account).and_return(mascot_account)
    allow(Settings::Community).to receive(:staff_user_id).and_return(mascot_account.id)
    allow(Settings::Authentication).to receive(:providers).and_return(Authentication::Providers.available)
  end

  def create_auth_broadcasts
    [
      twitter_connect_broadcast, github_connect_broadcast, facebook_connect_broadcast,
      apple_connect_broadcast, forem_connect_broadcast, google_oauth2_connect_broadcast, mlh_connect_broadcast
    ]
  end

  def perform_welcome_call(user_id)
    sidekiq_perform_enqueued_jobs(only: Notifications::WelcomeNotificationWorker) do
      described_class.call(user_id)
    end
  end

  def perform_welcome_method(user_id, method, times: 1)
    times.times do
      sidekiq_perform_enqueued_jobs(only: Notifications::WelcomeNotificationWorker) do
        described_class.new(user_id).__send__(method)
      end
    end
  end

  def verify_provider_broadcast(user, provider_name)
    user.identities.update_all(provider: provider_name)
    user.notifications.delete_all
    perform_welcome_method(user.id, :send_authentication_notification, times: 2)
    expected_provider = (Authentication::Providers.enabled - [provider_name]).first
    expect(user.notifications.count).to eq(1)
    expect(user.notifications.reload.first.notifiable).to eq(public_send(:"#{expected_provider}_connect_broadcast"))
  end

  it "requires a valid user id" do
    expect { described_class.call(9999) }.to raise_error(ActiveRecord::RecordNotFound)
  end

  describe ".call" do
    it "skips notifications when unsubscribed or when no active broadcast exists", :aggregate_failures do
      user = create(:user, :without_profile, profile_image: nil, created_at: 1.week.ago)
      broadcast = create(:welcome_broadcast, active: false)

      expect do
        Timecop.freeze(1.week.ago + 4.hours) { perform_welcome_call(user.id) }
      end.not_to change(user.notifications, :count)

      broadcast.update!(active: true)
      user.notification_setting.update!(welcome_notifications: false)
      expect { perform_welcome_call(user.id) }.to not_change(user.notifications, :count)
    end

    # rubocop:disable RSpec/MultipleExpectations
    it "sends only 1 notification at a time, in the correct order" do
      omniauth_mock_providers_payload
      user = create(:user, :without_profile, :with_identity, profile_image: nil,
                                                             identities: ["github"], created_at: 1.day.ago)
      [welcome_broadcast, *create_auth_broadcasts, customize_feed_broadcast, customize_ux_broadcast,
       discuss_and_ask_broadcast, download_app_broadcast]

      expect { perform_welcome_call(user.id) }.to change(user.notifications, :count).by(1)
      expect(user.notifications.last.notifiable).to eq(welcome_broadcast)

      Timecop.travel(1.day.from_now)
      expect { perform_welcome_call(user.id) }.to change(user.notifications, :count).by(1)
      not_github = [
        apple_connect_broadcast,
        forem_connect_broadcast,
        google_oauth2_connect_broadcast,
        mlh_connect_broadcast,
      ].include?(user.notifications.last.notifiable)
      expect(not_github).to be(true)

      Timecop.travel(1.day.from_now)
      expect { perform_welcome_call(user.id) }.to change(user.notifications, :count).by(1)
      expect(user.notifications.last.notifiable).to eq(customize_feed_broadcast)

      Timecop.travel(2.days.from_now)
      expect { perform_welcome_call(user.id) }.to change(user.notifications, :count).by(1)
      expect(user.notifications.last.notifiable).to eq(customize_ux_broadcast)

      Timecop.travel(1.day.from_now)
      expect { perform_welcome_call(user.id) }.to change(user.notifications, :count).by(1)
      expect(user.notifications.last.notifiable).to eq(discuss_and_ask_broadcast)

      Timecop.travel(1.day.from_now)
      expect { perform_welcome_call(user.id) }.to change(user.notifications, :count).by(1)
      expect(user.notifications.last.notifiable).to eq(download_app_broadcast)
    ensure
      Timecop.return
    end
    # rubocop:enable RSpec/MultipleExpectations
  end

  describe "#send_welcome_notification" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }

    it "skips newly-created users, sends once without duplicates once eligible, and skips welcome-thread commenters",
       :aggregate_failures do
      welcome_broadcast
      perform_welcome_method(user.id, :send_welcome_notification)
      expect(user.notifications.count).to eq(0)

      user.update_columns(created_at: 4.hours.ago)
      perform_welcome_method(user.id, :send_welcome_notification, times: 2)
      expect(user.notifications.count).to eq(1)
      expect(user.notifications.first.notifiable).to eq(welcome_broadcast)

      user.notifications.delete_all
      allow(Settings::Community).to receive(:staff_user_id).and_return(staff_account.id)
      create(:comment, commentable: welcome_thread, commentable_type: "Article", user: user)
      expect do
        perform_welcome_method(user.id, :send_welcome_notification)
      end.not_to change(user.notifications, :count)
    end
  end

  describe "#send_authentication_notification" do
    before { omniauth_mock_providers_payload }

    it "skips new or fully-connected users, skips connected providers, and sends per-provider broadcasts once",
       :aggregate_failures do
      create_auth_broadcasts
      user = create(:user, :without_profile, :with_identity, profile_image: nil)

      perform_welcome_method(user.id, :send_authentication_notification)
      expect(Notification).not_to have_received(:send_welcome_notification)

      user.update_columns(created_at: 1.day.ago)
      perform_welcome_method(user.id, :send_authentication_notification)
      expect(Notification).not_to have_received(:send_welcome_notification)

      user.identities.where.not(provider: %w[twitter github]).delete_all
      perform_welcome_method(user.id, :send_authentication_notification)
      expect(Notification).not_to have_received(:send_welcome_notification).with(user.id, github_connect_broadcast.id)

      user.identities.where.not(id: user.identities.first.id).delete_all
      Authentication::Providers.available.each { |provider_name| verify_provider_broadcast(user, provider_name) }
    end
  end

  describe "#send_feed_customization_notification" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }

    it "skips new users and users following 2 tags, and sends once without duplicates for 0 tag follows",
       :aggregate_failures do
      customize_feed_broadcast
      perform_welcome_method(user.id, :send_feed_customization_notification)
      expect(Notification).not_to have_received(:send_welcome_notification)

      user.update_columns(created_at: 3.days.ago)
      perform_welcome_method(user.id, :send_feed_customization_notification, times: 2)
      expect(user.notifications.count).to eq(1)
      expect(user.notifications.first.notifiable).to eq(customize_feed_broadcast)

      user.notifications.delete_all
      2.times { user.follow(create(:tag)) }
      expect do
        perform_welcome_method(user.id, :send_feed_customization_notification)
      end.not_to change(user.notifications, :count)
    end
  end

  describe "#send_ux_customization_notification" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }

    it "skips newly-created users and sends once without duplicates after 5 days", :aggregate_failures do
      customize_ux_broadcast
      perform_welcome_method(user.id, :send_ux_customization_notification)
      expect(Notification).not_to have_received(:send_welcome_notification)

      user.update_columns(created_at: 5.days.ago)
      perform_welcome_method(user.id, :send_ux_customization_notification, times: 2)
      expect(user.notifications.count).to eq(1)
      expect(user.notifications.first.notifiable).to eq(customize_ux_broadcast)
    end
  end

  describe "#send_discuss_and_ask_notification" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }
    let(:ask_question_broadcast) { create(:ask_question_broadcast) }
    let(:start_discussion_broadcast) { create(:start_discussion_broadcast) }

    it "selects the right discuss/ask broadcast across user age and article-tag states without duplicates",
       :aggregate_failures do
      discuss_and_ask_broadcast
      ask_question_broadcast
      start_discussion_broadcast

      perform_welcome_method(user.id, :send_discuss_and_ask_notification)
      expect(Notification).not_to have_received(:send_welcome_notification)

      user.update_columns(created_at: 6.days.ago)
      perform_welcome_method(user.id, :send_discuss_and_ask_notification, times: 2)
      expect(user.notifications.count).to eq(1)
      expect(user.notifications.first.notifiable).to eq(discuss_and_ask_broadcast)

      user.notifications.delete_all
      discuss_article = create(:article, tags: "discuss", user: user, with_main_image: false)
      perform_welcome_method(user.id, :send_discuss_and_ask_notification)
      expect(user.notifications.count).to eq(1)
      expect(user.notifications.reload.first.notifiable).to eq(ask_question_broadcast)

      user.notifications.delete_all
      create(:article, tags: "explainlikeimfive", user: user, with_main_image: false)
      expect do
        perform_welcome_method(user.id, :send_discuss_and_ask_notification)
      end.not_to change(user.notifications, :count)

      discuss_article.update_column(:published, false)
      perform_welcome_method(user.id, :send_discuss_and_ask_notification)
      expect(user.notifications.count).to eq(1)
      expect(user.notifications.reload.first.notifiable).to eq(start_discussion_broadcast)
    end
  end

  describe "#send_download_app_notification" do
    let(:user) { create(:user, :without_profile, profile_image: nil) }

    it "skips newly-created users and sends once without duplicates after 7 days", :aggregate_failures do
      download_app_broadcast
      perform_welcome_method(user.id, :send_download_app_notification)
      expect(Notification).not_to have_received(:send_welcome_notification)

      user.update_columns(created_at: 7.days.ago)
      perform_welcome_method(user.id, :send_download_app_notification, times: 2)
      expect(user.notifications.count).to eq(1)
      expect(user.notifications.first.notifiable).to eq(download_app_broadcast)
    end
  end
end
