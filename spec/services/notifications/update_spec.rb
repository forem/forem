require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Notifications::Update, type: :service do
  let_it_be(:author, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile)
  end
  let_it_be(:actor, refind: true) { create(:user, :without_profile) }
  let_it_be(:recipients, refind: true) do
    create_list(:user, 2, :without_profile, profile_image: nil)
  end
  let_it_be(:article, refind: true) { create(:article, user: author, with_main_image: false) }

  def create_notifications(notifiable:, action: nil)
    recipients.map { |recipient| create(:notification, user: recipient, notifiable: notifiable, action: action) }
  end

  context "when updating notifications of an article" do
    it "updates all notifications with the same action", :aggregate_failures do
      notifications = create_notifications(notifiable: article, action: "Published")

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil

      described_class.call(article, "Published")

      notifications.each(&:reload)

      notifications.each do |notification|
        expect(notification.json_data["article"]["id"]).to eq(article.id)
        expect(notification.json_data["user"]["id"]).to eq(article.user.id)
        expect(notification.json_data["organization"]).to be_nil
      end
    end

    it "does not update notifications with a different action" do
      notifications = create_notifications(notifiable: article, action: nil)

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil

      described_class.call(article, "Published")

      notifications.each(&:reload)

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil
    end
  end

  context "when updating notifications of an organization article" do
    let_it_be(:organization, refind: true) { create(:organization) }
    let_it_be(:article, refind: true) do
      create(:article, user: author, organization: organization, with_main_image: false)
    end

    it "updates all notifications with the same action", :aggregate_failures do
      notifications = create_notifications(notifiable: article, action: "Published")

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil

      described_class.call(article, "Published")

      notifications.each(&:reload)

      notifications.each do |notification|
        expect(notification.json_data["article"]["id"]).to eq(article.id)
        expect(notification.json_data["user"]["id"]).to eq(article.user.id)
        expect(notification.json_data["organization"]["id"]).to eq(article.organization.id)
      end
    end

    it "does not update notifications with a different action" do
      notifications = create_notifications(notifiable: article, action: nil)

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil

      described_class.call(article, "Published")

      notifications.each(&:reload)

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil
    end
  end

  context "when updating notifications on a comment" do
    let(:comment) { create(:comment, user: actor, commentable: article) }

    it "updates all notifications", :aggregate_failures do
      notifications = create_notifications(notifiable: comment)

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil

      described_class.call(comment)

      notifications.each(&:reload)

      notifications.each do |notification|
        expect(notification.json_data["comment"]["id"]).to eq(comment.id)
        expect(notification.json_data["user"]["id"]).to eq(comment.user.id)
        expect(notification.json_data["organization"]).to be_nil
      end
    end
  end

  context "when updating notifications on a reaction" do
    let(:reaction) { create(:reaction, user: actor, reactable: article) }

    it "does not update notifications", :aggregate_failures do
      notifications = create_notifications(notifiable: reaction)

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil

      described_class.call(reaction)

      notifications.each(&:reload)

      expect(notifications.first.json_data).to be_nil
      expect(notifications.last.json_data).to be_nil
    end
  end
end
