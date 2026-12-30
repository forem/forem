FactoryBot.define do
  factory :ahoy_message, class: "Ahoy::Message" do
    user
  end

  factory :ahoy_visit, class: "Ahoy::Visit" do
    user
    started_at { Timecop.freeze(Time.zone.now) }
  end

  factory :ahoy_event, class: "Ahoy::Event" do
    user
    # attributes_for can run before Active Record defines the visit_id/user readers.
    visit do
      unless respond_to?(:visit_id) && visit_id
        association(:ahoy_visit, user: respond_to?(:user) ? user : nil)
      end
    end
    time { Timecop.freeze(Time.zone.now) }
    name { "Clicked Welcome Notification" }
    properties { { title: "welcome_notification_welcome_thread" } }
  end
end
