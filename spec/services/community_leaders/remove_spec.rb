require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe CommunityLeaders::Remove, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:level_1_leader, refind: true) do
    create(:user, :without_profile, :community_leader_level_1, profile_image: nil)
  end
  let_it_be(:level_2_leader, refind: true) do
    create(:user, :without_profile, :community_leader_level_2, profile_image: nil)
  end

  it "revokes a level 1 leader role" do
    described_class.call(level_1_leader)
    expect(level_1_leader.community_leader?).to be false
  end

  it "revokes a level 2 leader role" do
    described_class.call(level_2_leader)
    expect(level_2_leader.community_leader?).to be false
  end

  it "leaves the trusted role in place" do
    level_1_leader.add_role(:trusted)
    described_class.call(level_1_leader)
    expect(level_1_leader.has_trusted_role?).to be true
  end

  it "is a no-op for a non-leader and returns success" do
    result = described_class.call(user)
    expect(result.success?).to be true
    expect(user.community_leader?).to be false
  end

  it "busts the user-info cache when a role is removed" do
    allow(level_1_leader).to receive(:touch)

    described_class.call(level_1_leader)

    expect(level_1_leader).to have_received(:touch)
  end

  it "does not bust the cache when there is nothing to remove" do
    allow(user).to receive(:touch)

    described_class.call(user)

    expect(user).not_to have_received(:touch)
  end

  it "resaves the user's articles so feed cards drop the leader icon" do
    allow(Users::ResaveArticlesWorker).to receive(:perform_async)

    described_class.call(level_1_leader)

    expect(Users::ResaveArticlesWorker).to have_received(:perform_async).with(level_1_leader.id)
  end

  it "does not resave articles when there is nothing to remove" do
    allow(Users::ResaveArticlesWorker).to receive(:perform_async)

    described_class.call(user)

    expect(Users::ResaveArticlesWorker).not_to have_received(:perform_async)
  end
end
