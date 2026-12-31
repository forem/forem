require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Moderator::SinkArticles, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:moderator) { create(:user, :trusted, :without_profile, profile_image: nil) }
  let_it_be(:spam_user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:articles, refind: true) do
    create_list(:article, 3, user: spam_user, with_tags: false, with_main_image: false)
  end
  let(:scores) { -> { spam_user.articles.reload.pluck(:score) } }
  let(:vomit_reaction) { create(:reaction, reactable: spam_user, user: moderator, category: "vomit") }

  describe "#call" do
    it "lowers all of a user's articles' scores by 25 each if not confirmed" do
      vomit_reaction
      expect do
        sidekiq_perform_enqueued_jobs(only: Moderator::SinkArticlesWorker) do
          described_class.call(spam_user.id)
        end
      end.to change(scores, :call).from([0, 0, 0]).to(contain_exactly(-25, -26, -28))
    end

    it "lowers all of the user's articles' scores by 50 each if confirmed" do
      vomit_reaction.update(status: "confirmed")
      expect do
        sidekiq_perform_enqueued_jobs(only: Moderator::SinkArticlesWorker) do
          described_class.call(spam_user.id)
        end
      end.to change(scores, :call).from([0, 0, 0]).to(contain_exactly(-50, -51, -53))
    end

    context "when removing a user vomit reaction" do
      before do
        # pretend we had a confirmed vomit on the user
        spam_user.articles.update(score: -50)
      end

      it "raises all of the user's articles but the moderation score" do
        expect do
          sidekiq_perform_enqueued_jobs(only: Moderator::SinkArticlesWorker) do
            described_class.call(spam_user.id)
          end
        end.to change(scores, :call).from([-50, -50, -50]).to(contain_exactly(-4, -3, -1))
      end
    end
  end
end
