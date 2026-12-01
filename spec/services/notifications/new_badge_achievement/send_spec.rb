require "rails_helper"

RSpec.describe Notifications::NewBadgeAchievement::Send, type: :service do
  let(:badge) { create(:badge, credits_awarded: 7) }
  let(:badge_achievement) { create(:badge_achievement, badge: badge) }
  let(:blank_badge_achievement) { create(:badge_achievement, rewarding_context_message: nil) }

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
      allow(Notifications).to receive(:badge_achievement_insert_sql).and_call_original
      native = described_class.call(badge_achievement)
      expect(Notifications).to have_received(:badge_achievement_insert_sql)
      expect(native).to be_persisted

      duplicate = described_class.call(badge_achievement)
      expect(duplicate).not_to be_persisted

      Notification.delete_all
      allow(Notifications).to receive(:badge_achievement_insert_sql).and_return(nil)
      legacy = described_class.call(badge_achievement)
      expect(native.json_data).to eq(legacy.json_data)
    end
  end
end
