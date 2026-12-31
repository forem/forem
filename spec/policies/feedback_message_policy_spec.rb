require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe FeedbackMessagePolicy, type: :policy do
  before_all { RequestStore.clear! }

  let_it_be(:user, refind: true) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:admin) { create(:user, :admin, :without_profile, profile_image: nil) }
  let_it_be(:super_admin) { create(:user, :super_admin, :without_profile, profile_image: nil) }
  let_it_be(:unrestricted) do
    create(:user, :single_resource_admin, :without_profile, profile_image: nil, resource: FeedbackMessage)
  end

  describe "#read? and #resolve?" do
    it "denies ordinary and nil users", :aggregate_failures do
      expect { described_class.new(nil, :feedback_message) }.to raise_error(ApplicationPolicy::UserRequiredError)
      expect(described_class.new(user, :feedback_message).read?).to be(false)
      expect(described_class.new(user, :feedback_message).resolve?).to be(false)
    end

    it "allows admin, super_admin, and legacy unrestricted FeedbackMessage grants to read and resolve",
       :aggregate_failures do
      [admin, super_admin, unrestricted].each do |actor|
        policy = described_class.new(actor, :feedback_message)
        expect(policy.read?).to be(true)
        expect(policy.resolve?).to be(true)
        expect(policy.unrestricted?).to be(true)
      end
    end

    it "allows restricted resolve-only grants to resolve but NOT read", :aggregate_failures do
      user.add_role(:single_resource_admin, FeedbackMessage)
      SubPermissions.update_grant(
        user: user,
        resource_type: "FeedbackMessage",
        sub_permissions: SubPermissions.build(allow: %w[resolve]),
      )

      policy = described_class.new(user, :feedback_message)
      expect(policy.read?).to be(false)
      expect(policy.unrestricted?).to be(false)
      expect(policy.resolve?).to be(true)
    end

    it "fails closed when allow is empty or caller is suspended/spam", :aggregate_failures do
      user.add_role(:single_resource_admin, FeedbackMessage)
      SubPermissions.update_grant(
        user: user,
        resource_type: "FeedbackMessage",
        sub_permissions: SubPermissions.build(allow: []),
      )
      expect(described_class.new(user, :feedback_message).resolve?).to be(false)

      SubPermissions.update_grant(
        user: user,
        resource_type: "FeedbackMessage",
        sub_permissions: SubPermissions.build(allow: %w[resolve]),
      )
      user.add_role(:suspended)
      expect(described_class.new(user, :feedback_message).resolve?).to be(false)
      expect(described_class.new(user, :feedback_message).read?).to be(false)
    end
  end
end
