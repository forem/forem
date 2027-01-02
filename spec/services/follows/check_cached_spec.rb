require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Follows::CheckCached, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:other_user) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:tag) { create(:tag) }

  it "checks if following a thing and returns true if they are" do
    user.follow(other_user)
    expect(described_class.call(user, "User", other_user.id)).to be(true)
  end

  it "checks if following a thing and returns false if they are not" do
    expect(described_class.call(user, "User", other_user.id)).to be(false)
  end

  it "checks tag follows" do
    user.follow(tag)
    expect(described_class.call(user, "Tag", tag.id)).to be(true)
  end

  it "raises when the followable does not exist" do
    expect { described_class.call(user, "User", 0) }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it "loads only the followable's id" do
    follower = user
    followable_id = other_user.id
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      described_class.call(follower, "User", followable_id)
    end
    expect(queries).to include(a_string_including('SELECT "users"."id" FROM "users"'))
    expect(queries).not_to include(a_string_including('SELECT "users".* FROM "users"'))
  end

  describe ".read_multi" do
    let_it_be(:not_followed) { create(:user, :without_profile, profile_image: nil) }

    let(:cache) { ActiveSupport::Cache::MemoryStore.new }
    let(:followed) { other_user }
    let(:checks) { [[user, "User", followed.id], [user, "User", not_followed.id], [nil, "User", followed.id]] }

    before do
      allow(Rails).to receive(:cache).and_return(cache)
      user.follow(followed)
    end

    it "returns only already-cached results, in a single cache read" do
      described_class.call(user, "User", followed.id)
      allow(cache).to receive(:read_multi).and_call_original

      prefetched = described_class.read_multi(checks)

      expect(cache).to have_received(:read_multi).once
      expect(prefetched.values).to eq([true])
    end

    it "returns the same results as .call while skipping per-check cache reads" do
      described_class.call(user, "User", not_followed.id)
      prefetched = described_class.read_multi(checks)
      allow(cache).to receive(:read).and_call_original
      allow(cache).to receive(:fetch).and_call_original

      results = checks.map { |args| described_class.call(*args, prefetched) }

      expect(results).to eq([true, false, false])
      expect(cache).not_to have_received(:read)
      expect(cache).not_to have_received(:fetch)
      expect(described_class.read_multi(checks).values).to contain_exactly(true, false)
    end

    it "returns an empty hash without reading the cache when there is nothing to check" do
      allow(cache).to receive(:read_multi)

      expect(described_class.read_multi([[nil, "User", followed.id]])).to eq({})
      expect(cache).not_to have_received(:read_multi)
    end
  end

  describe ".fill_followable_misses" do
    let_it_be(:unfollowed_tag) { create(:tag) }

    let(:cache) { ActiveSupport::Cache::MemoryStore.new }
    let(:followed_tag) { tag }

    before do
      allow(Rails).to receive(:cache).and_return(cache)
      user.follow(followed_tag)
    end

    it "batches uncached Tag checks with string or integer ids and skips nonexistent ids" do
      ids = [followed_tag.id.to_s, unfollowed_tag.id]
      missing_id = Tag.maximum(:id).to_i + 1
      allow(cache).to receive(:write_multi).and_call_original

      prefetched = described_class.fill_followable_misses(
        user,
        "Tag",
        ids + [missing_id],
        {},
      )

      expect(cache).to have_received(:write_multi).once
      expect(described_class.call(user, "Tag", followed_tag.id.to_s, prefetched)).to be(true)
      expect(described_class.call(user, "Tag", unfollowed_tag.id, prefetched)).to be(false)
      expect { described_class.call(user, "Tag", missing_id, prefetched) }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
