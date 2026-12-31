require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Mention do
  before_all { RequestStore.clear! }

  let_it_be(:author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) { create(:article, user: author, with_tags: false, with_main_image: false) }

  describe ".create_all" do
    let(:comment) do
      build_stubbed(
        :comment,
        user: author,
        commentable: build_stubbed(:podcast_episode, podcast: build_stubbed(:podcast, image: nil)),
      )
    end

    it "enqueues a job to default queue" do
      expect do
        described_class.create_all(comment)
      end.to change(Mentions::CreateAllWorker.jobs, :size).by(1)
    end
  end

  describe "validations" do
    it { is_expected.to validate_presence_of(:mentionable_type) }

    context "when validating uniqueness of user_id" do
      let_it_be(:other_article) { create(:article, user: author, with_tags: false, with_main_image: false) }
      let_it_be(:mention) { create(:mention, user: user, mentionable: article) }

      it "is scoped to mentionable_id and mentionable_type" do
        duplicate_mention = build(:mention, user: user, mentionable: mention.mentionable)

        expect(duplicate_mention).not_to be_valid
      end

      it "allows the same user_id for different mentionable_id and mentionable_type" do
        other_mention = build(:mention, user: user, mentionable: other_article)

        expect(other_mention).to be_valid
      end
    end

    context "when mentionable is invalid" do
      let(:comment) { build(:comment, user: author, commentable: nil) }

      it "is invalid" do
        mention = build(:mention, user: user, mentionable: comment)

        expect(mention).not_to be_valid
      end
    end

    context "when a persisted mentionable fails an unrelated validation" do
      before { article.update_column(:cached_tag_list, "a" * 127) }

      it "is still valid (regression for forem/forem#24064)", :aggregate_failures do
        expect(article.reload).not_to be_valid
        expect(build(:mention, user: user, mentionable: article)).to be_valid
      end
    end
  end

  describe "associations" do
    it { is_expected.to belong_to(:user) }
    it { is_expected.to belong_to(:mentionable) }
    it { is_expected.to have_db_index(%i[mentionable_id mentionable_type]) }
    it { is_expected.to have_db_index(%i[mentionable_type created_at mentionable_id]) }
  end

  describe "callbacks" do
    let(:mention) { build(:mention, user: user, mentionable: article) }

    it "enqueues SendEmailNotificationWorker after create" do
      allow(Mentions::SendEmailNotificationWorker).to receive(:perform_async)

      mention.save

      expect(Mentions::SendEmailNotificationWorker).to have_received(:perform_async).with(mention.id)
    end
  end
end
