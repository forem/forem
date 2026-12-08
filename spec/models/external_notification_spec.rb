require "rails_helper"

RSpec.describe ExternalNotification do
  subject(:external_notification) { described_class.new(title: "Hello", body_markdown: "**Hi**") }

  it { is_expected.to validate_presence_of(:title) }
  it { is_expected.to validate_length_of(:title).is_at_most(250) }
  it { is_expected.to validate_presence_of(:body_markdown) }
  it { is_expected.to validate_length_of(:body_markdown).is_at_most(1_000) }

  it "stores the title and body in json_data" do
    expect(external_notification.json_data).to eq("title" => "Hello", "body_markdown" => "**Hi**")
  end

  it "renders the markdown as sanitized HTML" do
    external_notification.body_markdown = "**Hi** <img src=x onerror=alert(1)>"

    expect(external_notification.processed_html).to eq(%(<p><strong>Hi</strong> <img src="x"></p>\n))
  end

  it "deletes its notifications when destroyed" do
    external_notification.save!
    create(:notification, user: create(:user), notifiable: external_notification)

    expect { external_notification.destroy }.to change(Notification, :count).by(-1)
  end
end
