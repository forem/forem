require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe TagModerators::Add, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user)
  end
  let_it_be(:tag, refind: true) { create(:tag) }

  it "adds tag moderator role, updates notification settings, grants trusted role, touches tag, and returns success",
     :aggregate_failures do
    allow(TagModerators::AddTrustedRole).to receive(:call).and_call_original
    tag.update_columns(updated_at: 1.day.ago)
    result = nil

    expect do
      result = described_class.call(user.id, tag.id)
    end.to(change { tag.reload.updated_at })

    expect(result.success?).to be true
    expect(user.tag_moderator?(tag: tag)).to be true
    expect(user.reload.notification_setting.email_tag_mod_newsletter?).to be true
    expect(TagModerators::AddTrustedRole).to have_received(:call).with(user)
  end

  it "autosupports tag" do
    tag.update!(supported: false)
    described_class.call(user.id, tag.id)
    expect(tag.reload.supported?).to be true
  end

  it "returns error when notification setting is not updated" do
    setting = instance_double(Users::NotificationSetting, update: false, errors_as_sentence: "invalid values")
    double_user = instance_double(User, notification_setting: setting, id: -1)
    allow(User).to receive(:find).with(double_user.id).and_return(double_user)
    result = described_class.call(double_user.id, tag.id)
    expect(result.success?).to be false
    expect(result.errors).to eq("invalid values")
  end
end
