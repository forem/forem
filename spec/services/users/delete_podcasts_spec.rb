require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::DeletePodcasts do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:podcast, refind: true) { create(:podcast, creator: user) }

  before_all do
    create(:podcast_ownership, owner: user, podcast: podcast)
  end

  context "when podcast is owned by multiple users" do
    before do
      create(:podcast_ownership, owner: other_user, podcast: podcast)
    end

    it "only removes ownership from the given user", :aggregate_failures do
      expect do
        expect do
          described_class.call(user)
        end.not_to change(Podcast, :count)
      end.to change(PodcastOwnership, :count).by(-1)
    end
  end

  context "when podcast is owned by one user" do
    it "removes ownership from the given user and deletes the podcast", :aggregate_failures do
      expect do
        expect do
          described_class.call(user)
        end.to change(Podcast, :count).by(-1)
      end.to change(PodcastOwnership, :count).by(-1)
    end

    it "keeps the podcast when its cache bust can't be enqueued, so a retry busts it", :aggregate_failures do
      allow(Podcasts::BustCacheWorker).to receive(:perform_in).and_raise(Redis::CannotConnectError)

      expect { described_class.call(user) }.to raise_error(Redis::CannotConnectError)
      expect(Podcast.exists?(podcast.id)).to be(true)
      expect(PodcastOwnership.where(owner: user)).to exist

      allow(Podcasts::BustCacheWorker).to receive(:perform_in).and_call_original
      sidekiq_assert_enqueued_with(job: Podcasts::BustCacheWorker, args: [podcast.path]) do
        described_class.call(user)
      end
      expect(Podcast.exists?(podcast.id)).to be(false)
    end

    it "busts the deleted podcast's cache in the background" do
      allow(EdgeCache::BustPodcast).to receive(:call)

      sidekiq_assert_enqueued_with(job: Podcasts::BustCacheWorker, args: [podcast.path]) do
        described_class.call(user)
      end
      expect(EdgeCache::BustPodcast).not_to have_received(:call)
    end
  end
end
