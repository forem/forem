require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.shared_examples "a valid mentionable" do
  let(:mailer_class) { NotifyMailer }
  let(:mailer) { double }
  let(:message_delivery) { double }

  context "with a mention" do
    it "calls on NotifyMailer" do
      allow(mailer_class).to receive(:with).and_return(mailer)
      allow(mailer).to receive(:new_mention_email).and_return(message_delivery)
      allow(message_delivery).to receive(:deliver_now)

      worker.perform(mention.id)

      expect(mailer_class).to have_received(:with).with(mention: mention)
      expect(mailer).to have_received(:new_mention_email)
      expect(message_delivery).to have_received(:deliver_now)
    end
  end

  context "without a mention" do
    it "does not error" do
      expect { worker.perform(nil) }.not_to raise_error
    end

    it "does not call NotifyMailer" do
      worker.perform(nil) do
        expect(NotifyMailer).not_to have_received(:new_mention_email)
      end
    end
  end
end

RSpec.describe Mentions::SendEmailNotificationWorker, type: :worker do
  include_examples "#enqueues_on_correct_queue", "default", 1

  describe "#perform" do
    before_all { RequestStore.clear! }

    let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:article_author) { create(:user, :without_profile, profile_image: nil) }
    let_it_be(:article) { create(:article, user: article_author, with_tags: false, with_main_image: false) }
    let_it_be(:comment, refind: true) { create(:comment, user_id: user.id, commentable: article) }
    let_it_be(:comment_mention) do
      create(:mention, user_id: user.id, mentionable_id: comment.id, mentionable_type: "Comment")
    end
    let_it_be(:article_mention) do
      create(:mention, user_id: user.id, mentionable_id: article.id, mentionable_type: "Article")
    end
    let(:worker) { subject }

    it_behaves_like "a valid mentionable" do
      let(:mention) { comment_mention }
    end

    it_behaves_like "a valid mentionable" do
      let(:mention) { article_mention }
    end

    context "when mentionable author is spam or mentionable is flagged" do
      let(:mention) { comment_mention }

      it "does not send an email when the mentionable author is marked as spam" do
        allow(NotifyMailer).to receive(:with)
        comment.user.add_role(:spam)

        worker.perform(mention.id)

        expect(NotifyMailer).not_to have_received(:with)
      end

      it "does not send an email when the mentionable has a negative score" do
        allow(NotifyMailer).to receive(:with)
        comment.update_column(:score, -3)

        worker.perform(mention.id)

        expect(NotifyMailer).not_to have_received(:with)
      end
    end
  end
end
