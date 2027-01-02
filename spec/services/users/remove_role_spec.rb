require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe Users::RemoveRole, type: :service do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, profile_image: nil) }

  it "removes roles from users", :aggregate_failures do
    user.add_role(:trusted)
    role = user.roles.first
    resource_type = nil
    args = { user: user, role: role, resource_type: resource_type }
    role_removal = described_class.call(**args)

    expect(role_removal.success).to be true
    expect(role_removal.error_message).to be_nil
    expect(user.roles.count).to eq 1
  end

  it "removes :single_resource_admin roles from users", :aggregate_failures do
    user.add_role(:single_resource_admin)
    role = user.roles.first
    resource_type = "Comment"
    args = { user: user, role: role, resource_type: resource_type }
    role_removal = described_class.call(**args)

    expect(role_removal.success).to be true
    expect(role_removal.error_message).to be_nil
    expect(user.roles.count).to eq 1
  end

  context "when removing tag mod role" do
    let_it_be(:tag, refind: true) { create(:tag, name: "ruby") }
    let_it_be(:go_tag, refind: true) { create(:tag, name: "go") }

    before do
      user.add_role(:tag_moderator, tag)
      user.add_role(:tag_moderator, go_tag)
    end

    it "removes the role (with resource_id)" do
      expect(user.tag_moderator?(tag: tag)).to be true
      described_class.call(user: user, role: "tag_moderator", resource_type: "Tag", resource_id: tag.id)
      user.reload
      expect(user.tag_moderator?(tag: tag)).to be false
    end

    it "doesn't remove other tag mod role" do
      described_class.call(user: user, role: "tag_moderator", resource_type: "Tag", resource_id: go_tag.id)
      user.reload
      expect(user.tag_moderator?(tag: tag)).to be true
    end

    it "touches the resource" do
      tag.update_columns(updated_at: 1.day.ago)
      expect do
        described_class.call(user: user, role: "tag_moderator", resource_type: "Tag", resource_id: tag.id)
      end.to(change { tag.reload.updated_at })
    end
  end

  it "returns an error if there is an issue removing the role" do
    allow(user).to receive(:remove_role).and_raise(StandardError)
    args = { user: user, role: nil, resource_type: nil }
    role_removal = described_class.call(**args)

    expect(role_removal.success).to be false
  end

  # to update profile header cache
  it "touches users profile" do
    user.add_role(:spam)
    profile = instance_double(Profile)
    allow(user).to receive(:profile).and_return(profile)
    allow(profile).to receive(:touch)
    described_class.call(user: user, role: :spam, resource_type: nil)
    expect(profile).to have_received(:touch)
  end

  context "when removing a community leader role" do
    before { user.add_role(:community_leader_level_1) }

    it "removes the role, touches the user, and resaves the user's articles", :aggregate_failures do
      allow(user).to receive(:touch).and_call_original
      allow(Users::ResaveArticlesWorker).to receive(:perform_async)

      result = described_class.call(user: user, role: "community_leader_level_1", resource_type: nil)

      expect(result.success).to be(true)
      expect(user.reload.community_leader?).to be(false)
      expect(user).to have_received(:touch)
      expect(Users::ResaveArticlesWorker).to have_received(:perform_async).with(user.id)
    end
  end
end
