require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe PushNotifications::Send, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:user2, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:consumer_app_ios, refind: true) { create(:consumer_app, platform: Device::IOS) }
  let_it_be(:consumer_app_android, refind: true) { create(:consumer_app, platform: Device::ANDROID) }
  let_it_be(:bad_consumer_app, refind: true) { create(:consumer_app, auth_key: nil) }

  let(:params) do
    {
      user_ids: [user.id],
      title: "Alert",
      body: "some alert here",
      payload: ""
    }
  end
  let(:many_targets_params) do
    {
      user_ids: [user.id, user2.id],
      title: "Alert 2",
      body: "some other alert",
      payload: ""
    }
  end

  before do
    allow(ApplicationConfig).to receive(:[]).with("RPUSH_IOS_PEM").and_return("dGVzdGluZw==")
    allow(ApplicationConfig).to receive(:[]).with("RPUSH_FCM_KEY").and_return("dGVzdGluZw==")
    allow(ApplicationConfig).to receive(:[]).and_return("stub")
  end

  context "with no devices for user" do
    it "does nothing", :aggregate_failures do
      described_class.call(**params)

      sidekiq_assert_no_enqueued_jobs(only: PushNotifications::DeliverWorker)
    end
  end

  context "with devices for one user" do
    it "creates a notification and enqueues it for an operational consumer app", :aggregate_failures do
      create(:device, user: user, consumer_app: consumer_app_ios)
      mocked_objects = mock_rpush(consumer_app_ios)

      described_class.call(**params)

      expect(mocked_objects[:rpush_notification]).to have_received(:save!).once

      sidekiq_assert_enqueued_jobs(1, only: PushNotifications::DeliverWorker)
    end

    it "creates a single notification for each of the user's devices when they have multiple" do
      devices = create_list(:device, 2, user: user, consumer_app: consumer_app_ios)
      mocked_objects = mock_rpush(consumer_app_ios)

      described_class.call(**params)

      expect(mocked_objects[:rpush_notification]).to have_received(:save!).exactly(devices.size).times

      sidekiq_assert_enqueued_jobs(1, only: PushNotifications::DeliverWorker)
    end
  end

  context "with devices for multiple users" do
    let_it_be(:user_ios_device) { create(:device, user: user, consumer_app: consumer_app_ios) }
    let_it_be(:user2_ios_device) { create(:device, user: user2, consumer_app: consumer_app_ios) }
    let_it_be(:user2_android_device) do
      create(:device, user: user2, consumer_app: consumer_app_android, platform: Device::ANDROID)
    end

    it "creates a notification and enqueues it" do
      mocked_objects = mock_rpush(consumer_app_ios)

      described_class.call(**params)

      expect(mocked_objects[:rpush_notification]).to have_received(:save!).once

      sidekiq_assert_enqueued_jobs(1, only: PushNotifications::DeliverWorker)
    end

    it "creates a single notification for each of the user's devices when they have multiple" do
      ios_mocked_objects = mock_rpush(consumer_app_ios)
      android_mocked_objects = mock_rpush(consumer_app_android)

      described_class.call(**many_targets_params)

      expect(ios_mocked_objects[:rpush_notification]).to have_received(:save!).twice
      expect(android_mocked_objects[:rpush_notification]).to have_received(:save!).once

      sidekiq_assert_enqueued_jobs(1, only: PushNotifications::DeliverWorker)
    end
  end

  context "when associated to a non-operational ConsumerApp" do
    it "doesn't create any new (RPush) Push Notifications if non-operational" do
      create(:device, user: user, consumer_app: bad_consumer_app)
      bad_params = {
        user_ids: [user.id],
        title: "Alert 3",
        body: "some other alert!",
        payload: ""
      }

      mocked_objects = mock_rpush(bad_consumer_app)

      described_class.call(**bad_params)

      # rpush_notification was saved 0 times -> No new notifications were created
      expect(mocked_objects[:rpush_notification]).to have_received(:save!).exactly(0).times
    end
  end
end
