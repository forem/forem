require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe GithubRepo do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) do
    omniauth_mock_github_payload
    create(:user, :without_profile, :with_identity, identities: ["github"], profile_image: nil)
  end
  let_it_be(:repo, refind: true) { create(:github_repo, user: user) }

  before do
    omniauth_mock_github_payload
    allow(EdgeCache::PurgeByKey).to receive(:call)
  end

  describe "validations" do
    describe "builtin validations" do
      subject { repo }

      it { is_expected.to validate_presence_of(:name) }
      it { is_expected.to validate_presence_of(:url) }
      it { is_expected.to validate_uniqueness_of(:github_id_code) }
      it { is_expected.to validate_uniqueness_of(:url) }
      it { is_expected.to validate_url_of(:url) }
    end
  end

  context "when callbacks are triggered after save" do
    let(:repo) { build(:github_repo, user: user) }

    describe "clearing caches" do
      it "updates the user's updated_at" do
        old_updated_at = user.updated_at

        Timecop.travel(1.minute.from_now) do
          repo.save
        end

        expect(user.reload.updated_at.to_i > old_updated_at.to_i).to be(true)
      end

      it "busts only the user's profile details surrogate key" do
        repo.save

        expect(EdgeCache::PurgeByKey).to have_received(:call).with(
          user.profile_details_record_key,
          fallback_paths: user.profile_cache_bust_paths,
        )
      end
    end
  end

  describe ".upsert" do
    let(:params) do
      {
        github_id_code: generate(:github_id_code),
        name: Faker::Book.title,
        url: generate(:url)
      }
    end

    it "creates a new repo" do
      expect do
        described_class.upsert(user, **params)
      end.to change(described_class, :count).by(1)
    end

    it "creates a repo for the given user" do
      repo = described_class.upsert(user, **params)

      expect(repo.user_id).to eq(user.id)
    end

    it "returns an existing repo updated with new params" do
      new_name = Faker::Book.title

      new_repo = described_class.upsert(user, url: repo.url, name: new_name)

      expect(new_repo.id).to eq(repo.id)
      expect(repo.reload.name).to eq(new_name)
    end
  end

  describe "::update_to_latest" do
    it "enqueues GithubRepos::RepoSyncWorker" do
      repo.update(updated_at: 1.week.ago)
      allow(GithubRepos::RepoSyncWorker).to receive(:perform_bulk)
      described_class.update_to_latest
      expect(GithubRepos::RepoSyncWorker).to have_received(:perform_bulk).with([[repo.id]])
    end
  end
end
