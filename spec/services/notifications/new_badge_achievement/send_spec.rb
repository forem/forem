require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Notifications::NewBadgeAchievement::Send, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile) }
  let_it_be(:badge) { create(:badge, credits_awarded: 7) }
  let_it_be(:badge_achievement, refind: true) { create(:badge_achievement, user: user, badge: badge) }
  let_it_be(:blank_badge) { create(:badge) }
  let_it_be(:blank_badge_achievement, refind: true) do
    create(:badge_achievement, user: user, badge: blank_badge, rewarding_context_message: nil)
  end

  def expected_json_data(badge_achievement)
    {
      user: Notifications.user_data(badge_achievement.user),
      badge_achievement: {
        badge_id: badge_achievement.badge_id,
        rewarding_context_message: badge_achievement.rewarding_context_message,
        badge: {
          title: badge_achievement.badge.title,
          description: badge_achievement.badge.description,
          badge_image_url: badge_achievement.badge.badge_image_url,
          credits_awarded: badge_achievement.badge.credits_awarded
        }
      }
    }.to_json
  end

  it "creates a notification" do
    expect do
      described_class.call(badge_achievement)
    end.to change(Notification, :count).by(1)
  end

  it "creates a notification for the badge achievement user" do
    notification = described_class.call(blank_badge_achievement)
    expect(notification.user).to eq(blank_badge_achievement.user)
    json_data = notification.json_data.to_json
    expect(JSON.parse(json_data)).to eq(JSON.parse(expected_json_data(blank_badge_achievement)))
  end

  it "creates a notification for the badge achievement" do
    notification = described_class.call(badge_achievement)
    expect(notification.notifiable_id).to eq(badge_achievement.id)
    expect(notification.notifiable_type).to eq("BadgeAchievement")
  end

  it "creates a notification with no action" do
    notification = described_class.call(badge_achievement)
    expect(notification.action).to be_nil
  end

  it "creates a notification with the proper json data" do
    notification = described_class.call(badge_achievement)
    json_data = notification.json_data.to_json
    expect(JSON.parse(json_data)).to eq(JSON.parse(expected_json_data(badge_achievement)))
  end

  it "matches legacy Notification.create json_data and duplicate handling under UTC", :aggregate_failures do
    Time.use_zone("UTC") do
      generated = []
      allow(Notifications).to receive(:badge_achievement_insert_sql).and_wrap_original do |original, **kwargs|
        sql = original.call(**kwargs)
        generated << sql
        sql
      end
      allow(Notification).to receive(:create).and_call_original

      native = described_class.call(badge_achievement)
      expect(generated).to contain_exactly(a_kind_of(String))
      expect(Notification).not_to have_received(:create)
      expect(native).to be_persisted

      duplicate = described_class.call(badge_achievement)
      expect(generated).to contain_exactly(a_kind_of(String), a_kind_of(String))
      expect(duplicate).not_to be_persisted

      Notification.delete_all
      allow(Notifications).to receive(:badge_achievement_insert_sql).and_return(nil)
      legacy = described_class.call(badge_achievement)
      expect(native.json_data).to eq(legacy.json_data)
    end
  end
end
