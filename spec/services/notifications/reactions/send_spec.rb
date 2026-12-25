require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Notifications::Reactions::Send, type: :service do
  let_it_be(:user, refind: true) do
    RequestStore.clear!
    create(:user, :without_profile, profile_image: nil)
  end
  let_it_be(:subforem, refind: true) { create(:subforem) }
  let_it_be(:article, refind: true) do
    create(:article, user: user, subforem: subforem, with_tags: false, with_main_image: false)
  end
  let_it_be(:user2, refind: true) { create(:user, :without_profile) }
  let_it_be(:user3, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let(:article_reaction) { create(:reaction, reactable: article, user: user2) }

  def reaction_data(reaction)
    Notifications::Reactions::ReactionData.coerce(reaction).to_h
  end

  context "when data is invalid" do
    it "raises an exception" do
      invalid_data = reaction_data(article_reaction).except("reactable_id")
      expect do
        described_class.call(invalid_data, user)
      end.to raise_error(Notifications::Reactions::ReactionData::DataError)
    end
  end

  context "when an article receives a reaction" do
    subject(:result) { described_class.call(reaction_data(article_reaction), user) }

    it "creates a notification for the author with the first reaction", :aggregate_failures do
      expect { result }.to change(Notification, :count).by(1)

      notification = Notification.find(result.notification_id)
      expect(result.action).to eq(:saved)
      expect(notification.subforem_id).to eq(subforem.id)
      expect(notification.user_id).to eq(user.id)
      expect(notification.notifiable).to eq(article)
      expect(notification.json_data["user"]).to include("id" => user2.id, "name" => user2.name)
      expect(notification.json_data["reaction"]["reactable_id"]).to eq(article.id)
      siblings = notification.json_data["reaction"]["aggregated_siblings"]
      expect(siblings.map { |s| s["user"]["id"] }).to eq([user2.id])
    end

    context "when another user reacted earlier" do
      before do
        create(:reaction, reactable: article, user: user3, created_at: 1.day.ago)
      end

      it "creates one notification with both reactions and the latest actor", :aggregate_failures do
        expect { result }.to change(Notification, :count).by(1)

        notification = Notification.find(result.notification_id)
        expect(result.action).to eq(:saved)
        expect(notification.notifiable).to eq(article)
        expect(notification.notified_at).not_to be_nil
        expect(notification.json_data["user"]).to include("id" => user2.id, "name" => user2.name)
        expect(notification.json_data["reaction"]["reactable_id"]).to eq(article.id)
        siblings = notification.json_data["reaction"]["aggregated_siblings"]
        expect(siblings.map { |s| s["user"]["id"] }).to contain_exactly(user2.id, user3.id)
      end

      it "updates the existing notification's timestamp and reaction data in place", :aggregate_failures do
        notification = create(:notification, user: user, notifiable: article, action: "Reaction")
        notification.update_column(:notified_at, 1.day.ago)
        old_notified_at = notification.notified_at

        expect { result }.not_to change(Notification, :count)

        expect(result.action).to eq(:saved)
        expect(result.notification_id).to eq(notification.id)
        expect(notification.reload.notified_at).to be > old_notified_at
        expect(notification.json_data["user"]).to include("id" => user2.id, "name" => user2.name)
        expect(notification.json_data["reaction"]["reactable_id"]).to eq(article.id)
      end
    end
  end

  context "when an article reaction is destroyed" do
    subject(:result) { described_class.call(reaction_data(article_reaction.destroy), user) }

    it "leaves the count unchanged when there is no notification", :aggregate_failures do
      expect { result }.not_to change(Notification, :count)
      expect(result.action).to eq(:deleted)
    end

    it "deletes the matching notification for the last reaction", :aggregate_failures do
      notification = create(:notification, user: user, notifiable: article, action: "Reaction",
                                           subforem_id: subforem.id)

      expect { result }.to change(Notification, :count).by(-1)

      expect(Notification.exists?(id: notification.id)).to be(false)
      expect(result.action).to eq(:deleted)
    end

    it "keeps the notification with only the remaining reaction", :aggregate_failures do
      notification = create(:notification, user: user, notifiable: article, action: "Reaction")
      create(:reaction, reactable: article, user: user3)

      expect { result }.not_to change(Notification, :count)

      expect(result.action).to eq(:saved)
      expect(result.notification_id).to eq(notification.id)
      expect(notification.reload.notified_at).not_to be_nil
      expect(notification.json_data["user"]).to include("id" => user3.id, "username" => user3.username)
      siblings = notification.json_data["reaction"]["aggregated_siblings"]
      expect(siblings.map { |s| s["user"]["id"] }).to eq([user3.id])
    end
  end

  # regression test for #16627 and #16570
  context "when a found reaction has unexpected json data" do
    let(:existing_notification) do
      create(
        :notification,
        json_data: { user: {}, article: {} },
        action: "Reaction",
        user: user,
        notifiable: article,
        subforem_id: article.subforem_id,
      )
    end

    it "does not raise error" do
      reaction = create(:reaction, reactable: existing_notification.notifiable, user: user2)
      expect { described_class.call(reaction_data(reaction), user) }.not_to raise_error
    end
  end

  context "when the receiver is an organization" do
    subject(:result) { described_class.call(reaction_data(article_reaction), organization) }

    let(:organization) { create(:organization) }

    it "creates an article notification for the organization alone", :aggregate_failures do
      expect { result }.to change(Notification, :count).by(1)

      notification = Notification.find(result.notification_id)
      expect(result.action).to eq(:saved)
      expect(notification.organization_id).to eq(organization.id)
      expect(notification.user_id).to be_nil
      expect(notification.notifiable).to eq(article)
    end
  end

  context "when an existing notification was already read" do
    around do |example|
      Time.use_zone("UTC") { example.run }
    end

    let!(:existing_notification) do
      described_class.call(reaction_data(article_reaction), user)
      Notification.find_by!(user: user, notifiable: article, action: "Reaction").tap do |n|
        n.update_column(:read, true)
      end
    end

    it "keeps read=true via native SQL when siblings count does not grow" do
      allow(Notifications).to receive(:reaction_upsert_sql).and_call_original
      described_class.call(reaction_data(article_reaction), user)

      expect(Notifications).to have_received(:reaction_upsert_sql)
      expect(existing_notification.reload.read).to be(true)
    end

    it "resets read=false via native SQL when a new sibling reaction is added" do
      allow(Notifications).to receive(:reaction_upsert_sql).and_call_original
      create(:reaction, reactable: article, user: user3)
      described_class.call(reaction_data(article_reaction), user)

      expect(Notifications).to have_received(:reaction_upsert_sql)
      expect(existing_notification.reload.read).to be(false)
    end

    it "persists identical json_data via native SQL and legacy Ruby for article and comment reactions",
       :aggregate_failures do
      create(:reaction, reactable: article, user: user3, category: "unicorn")
      described_class.call(reaction_data(article_reaction), user)
      native_article_json = Notification.find_by!(user: user, notifiable: article, action: "Reaction").json_data

      Notification.delete_all
      allow(Notifications).to receive(:native_bulk_upsert_supported?).and_return(false)
      described_class.call(reaction_data(article_reaction), user)
      legacy_article_json = Notification.find_by!(user: user, notifiable: article, action: "Reaction").json_data
      expect(native_article_json).to eq(legacy_article_json)

      Notification.delete_all
      comment = create(:comment, commentable: article, user: user)
      comment_reaction = create(:reaction, reactable: comment, user: user2)
      allow(Notifications).to receive(:native_bulk_upsert_supported?).and_call_original
      described_class.call(reaction_data(comment_reaction), user)
      native_comment_json = Notification.find_by!(user: user, notifiable: comment, action: "Reaction").json_data

      Notification.delete_all
      allow(Notifications).to receive(:native_bulk_upsert_supported?).and_return(false)
      described_class.call(reaction_data(comment_reaction), user)
      legacy_comment_json = Notification.find_by!(user: user, notifiable: comment, action: "Reaction").json_data
      expect(native_comment_json).to eq(legacy_comment_json)
    end
  end
end
