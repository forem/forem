require "rails_helper"

RSpec.describe AsyncInfo do
  describe "#to_hash_for" do
    subject(:async_info) { described_class.to_hash(user: user, context: context) }

    let(:user) { create(:user) }
    let(:feed_style_preference) { Settings::UserExperience.feed_style }
    let(:context) { AsyncInfoController.new }

    # Because of edge caching considerations, I'm short-circuiting that check.  For the applicable
    # controller, we should always have an authenticated user and it is not edge cached.
    before { allow(context).to receive(:current_user).and_return(user) }

    it "has a policies key with an array of policies", :aggregate_failures do
      policies = async_info.fetch(:policies)
      expect(policies.length).to be > 0

      # All policy keys will have dom_class and forbidden
      expect(policies.map(&:keys).uniq).to eq([%i[dom_class visible]])

      expect(policies.map { |p| p.fetch(:dom_class) }.sort)
        .to eq(%w[js-policy-article-create js-policy-article-moderate js-policy-comment-create])
    end

    it "toggles js-policy-article-create visibility based on limit_post_creation_to_admins and admin role",
       :aggregate_failures do
      allow(FeatureFlag).to receive(:enabled?).with(:limit_post_creation_to_admins).and_return(true)

      non_admin_policies = described_class.to_hash(user: user, context: context).fetch(:policies)
      expect(non_admin_policies).to include(dom_class: "js-policy-article-create", visible: false)

      user.add_role(:admin)
      admin_policies = described_class.to_hash(user: user, context: context).fetch(:policies)
      expect(admin_policies).to include(dom_class: "js-policy-article-create", visible: true)
    end

    it "toggles js-policy-comment-create visibility based on limit_comment_creation_to_admins and admin role",
       :aggregate_failures do
      allow(Settings::General).to receive(:limit_comment_creation_to_admins).and_return(true)

      non_admin_policies = described_class.to_hash(user: user, context: context).fetch(:policies)
      expect(non_admin_policies).to include(dom_class: "js-policy-comment-create", visible: false)

      user.add_role(:admin)
      admin_policies = described_class.to_hash(user: user, context: context).fetch(:policies)
      expect(admin_policies).to include(dom_class: "js-policy-comment-create", visible: true)
    end

    it "reflects the user's community leader status" do
      expect(async_info[:community_leader]).to be(false)

      user.add_role(:community_leader_level_1)

      expect(described_class.to_hash(user: user, context: context)[:community_leader]).to be(true)
    end

    it "includes the user's remaining favorite allowance" do
      expect(async_info[:favorite_allowance]).to eq(0)

      user.update!(earned_favorites_count: 3)

      expect(described_class.to_hash(user: user, context: context)[:favorite_allowance]).to eq(3)
    end

    it "sends a nil favorite allowance for an admin curator" do
      user.add_role(:admin)
      user.add_role(:community_leader_level_1)

      expect(described_class.to_hash(user: user, context: context)[:favorite_allowance]).to be_nil
    end

    it "includes a list of admin_organization_ids for the current user" do
      org = create(:organization)
      create(:organization_membership, user: user, organization: org, type_of_user: "admin")

      payload = async_info
      expect(payload).to have_key(:admin_organization_ids)
      expect(payload[:admin_organization_ids]).to eq([org.id])
    end

    it "loads roles once for all role-based values" do
      user.add_role(:admin)
      user.reload
      role_queries = []
      subscriber = lambda do |_name, _started, _finished, _unique_id, payload|
        role_queries << payload[:sql] if payload[:sql].include?('FROM "roles"')
      end

      payload = nil
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { payload = async_info }

      expect(payload[:admin]).to be(true)
      # Only the eager roles load: moderator_for_tags/subforems answer from the loaded roles.
      expect(role_queries.size).to eq(1)
    end

    it "sets apple_auth to true for both @privaterelay.appleid.com and @private.icloud.com addresses" do
      expect(async_info[:apple_auth]).to be(false)

      allow(user).to receive(:email).and_return("relay@privaterelay.appleid.com")
      expect(described_class.to_hash(user: user, context: context)[:apple_auth]).to be(true)

      allow(user).to receive(:email).and_return("relay@private.icloud.com")
      expect(described_class.to_hash(user: user, context: context)[:apple_auth]).to be(true)
    end
  end
end
