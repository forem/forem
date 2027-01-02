require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Events::SendNotificationsWorker, type: :worker do
  describe "#perform" do
    before_all { RequestStore.clear! }

    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:event, refind: true) { create(:event, start_time: 23.hours.from_now + 30.minutes) }
    let_it_be(:signup, refind: true) { create(:event_signup, user: user, event: event) }

    def configure_signup(start_time:, notified_1_day_before:, notified_1_hour_before:)
      event.update_column(:start_time, start_time)
      signup.update_columns(
        notified_1_day_before: notified_1_day_before,
        notified_1_hour_before: notified_1_hour_before,
      )
    end

    context "when sending 1-day-before notifications" do
      it "sends a notification to a user signed up for an event starting in 23.5 hours" do
        configure_signup(
          start_time: 23.hours.from_now + 30.minutes,
          notified_1_day_before: false,
          notified_1_hour_before: false,
        )

        expect do
          described_class.new.perform
        end.to change(Notification, :count).by(1)

        notification = Notification.last
        expect(notification.user_id).to eq(user.id)
        expect(notification.notifiable_id).to eq(event.id)
        expect(notification.notifiable_type).to eq("Event")
        expect(notification.json_data["time"]).to eq("1 day")

        expect(signup.reload.notified_1_day_before).to be(true)
      end

      it "does not send a notification if already notified" do
        configure_signup(
          start_time: 23.hours.from_now,
          notified_1_day_before: true,
          notified_1_hour_before: false,
        )

        expect do
          described_class.new.perform
        end.not_to change(Notification, :count)
      end

      it "does not send a 1-day notification if event starts in less than 1 hour" do
        configure_signup(
          start_time: 30.minutes.from_now,
          notified_1_day_before: false,
          notified_1_hour_before: false,
        )

        expect do
          described_class.new.perform
        end.to change(Notification, :count).by(1) # It should send the 1-hour one instead!

        expect(signup.reload.notified_1_day_before).to be(false)
        expect(signup.reload.notified_1_hour_before).to be(true)
      end
    end

    context "when sending 1-hour-before notifications" do
      it "sends a notification to a user signed up for an event starting in 30 minutes" do
        configure_signup(
          start_time: 30.minutes.from_now,
          notified_1_day_before: true,
          notified_1_hour_before: false,
        )

        expect do
          described_class.new.perform
        end.to change(Notification, :count).by(1)

        notification = Notification.last
        expect(notification.user_id).to eq(user.id)
        expect(notification.notifiable_id).to eq(event.id)
        expect(notification.notifiable_type).to eq("Event")
        expect(notification.json_data["time"]).to eq("1 hour")

        expect(signup.reload.notified_1_hour_before).to be(true)
      end

      it "does not send a notification if already notified" do
        configure_signup(
          start_time: 30.minutes.from_now,
          notified_1_day_before: true,
          notified_1_hour_before: true,
        )

        expect do
          described_class.new.perform
        end.not_to change(Notification, :count)
      end

      it "does not send if event has already started" do
        configure_signup(
          start_time: 30.minutes.ago,
          notified_1_day_before: true,
          notified_1_hour_before: false,
        )

        expect do
          described_class.new.perform
        end.not_to change(Notification, :count)
      end
    end
  end
end
