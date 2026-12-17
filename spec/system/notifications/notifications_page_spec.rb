require "rails_helper"

RSpec.describe "Notifications page", :js do
  let(:alex) { create(:user, :without_profile) }
  let(:leslie) { create(:user, :without_profile) }

  before { sign_in alex }

  def validate_reply(id)
    fill_in "comment-textarea-for-#{id}", with: "thanks i guess"
    click_on("Submit")
    expect(page).to have_css("div.reply-sent-notice")

    click_on("Check it out")
    expect(page).to have_text("thanks i guess")
  end

  it "shows 1 notification and disappear after clicking it" do
    follow_instance = leslie.follow(alex)
    Notification.send_new_follower_notification_without_delay(follow_instance)

    visit "/"
    expect(page).to have_css("span#notifications-number", text: "1")
    click_on("notifications-link")
    expect(page).to have_no_css("span#notifications-number", text: "1")
  end

  context "when user is trusted", skip: "disabled pending moderation UI rework" do
    before do
      dev_user = create(:user)
      allow(User).to receive(:staff_account).and_return(dev_user)
      alex.add_role(:trusted)
    end

    def interact_with_each_emojis
      %w[heart thumbsdown vomit].each do |emoji|
        click_on(emoji)
        expect(page).to have_css(".reacted")
        click_on(emoji)
        expect(page).to have_no_css(".reacted")
      end
    end

    it "allows trusted user to moderate content" do
      article = create(:article, user: alex)
      comment = create(:comment, commentable: article, user: leslie)

      sidekiq_perform_enqueued_jobs

      visit "/notifications"
      expect(page).to have_css("div.spec-notification")

      interact_with_each_emojis
      click_on("Reply")

      validate_reply(comment.id)
    end
  end

  context "with welcome notifications" do
    let(:mascot_account) { create(:user, :without_profile) }

    before do
      allow(Notification).to receive(:send_welcome_notification).and_call_original
      allow(User).to receive(:mascot_account).and_return(mascot_account)
      allow(Settings::Community).to receive(:staff_user_id).and_return(mascot_account.id)
      alex.update!(created_at: 1.day.ago)
    end

    context "without tracking enabled" do
      before do
        create(:welcome_broadcast)
        sidekiq_perform_enqueued_jobs(only: Notifications::WelcomeNotificationWorker) do
          Broadcasts::WelcomeNotification::Generator.call(alex.id)
        end
      end

      it "renders the notification and does not track events", :aggregate_failures do
        visit "/notifications"

        expect(page).to have_css(".broadcast-content")
        expect(page).to have_css("#welcome_notification_welcome_thread")

        click_on("the welcome thread")

        expect(page).to have_current_path("/welcome")
        expect(Ahoy::Event.count).to eq(0)
      end
    end

    context "with tracking enabled" do
      before do
        create(:welcome_broadcast, :with_tracking)
        sidekiq_perform_enqueued_jobs(only: Notifications::WelcomeNotificationWorker) do
          Broadcasts::WelcomeNotification::Generator.call(alex.id)
        end
      end

      it "tracks exactly one welcome notification click", :aggregate_failures do
        visit "/notifications"

        # The Ahoy beacon can finish before or after navigation to /welcome.
        ahoy_status = Queue.new
        on_request = lambda do |*, payload|
          ahoy_status << payload[:status] if payload[:controller] == "Ahoy::EventsController"
        end

        ActiveSupport::Notifications.subscribed(on_request, "process_action.action_controller") do
          click_on("the welcome thread")
          expect(page).to have_current_path("/welcome")
          expect(ahoy_status.pop(timeout: Capybara.default_max_wait_time)).to eq(200)
        end

        expect(Ahoy::Event.pluck(:name)).to eq(["Clicked Welcome Notification"])
      end
    end
  end
end
