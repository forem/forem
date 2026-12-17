require "rails_helper"

RSpec.describe Moderator::DeleteUser, type: :service do
  let(:user) { create(:user, profile_image: nil) }

  describe ".call" do
    it "enqueues an admin-triggered Users::DeleteWorker without deleting inline", :aggregate_failures do
      sidekiq_assert_enqueued_with(job: Users::DeleteWorker, args: [user.id, true]) do
        described_class.call(user: user)
      end

      expect(User.exists?(user.id)).to be(true)
    end

    it "deletes the user, their follows, and their articles when the enqueued job runs", :aggregate_failures do
      follows = [create(:follow, follower: user), create(:follow, followable: user)]
      article = create(:article, user: user, with_tags: false, with_main_image: false)

      sidekiq_perform_enqueued_jobs(only: Users::DeleteWorker) do
        described_class.call(user: user)
      end

      expect(User.exists?(user.id)).to be(false)
      expect(Follow.where(id: follows.map(&:id))).to be_empty
      expect(Article.exists?(article.id)).to be(false)
    end
  end
end
