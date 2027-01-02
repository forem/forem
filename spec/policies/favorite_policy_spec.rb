require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe FavoritePolicy do
  subject(:policy) { described_class.new(user, article) }

  before_all { RequestStore.clear! }

  let_it_be(:base_user, refind: true) { create(:user, :without_profile, profile_image: nil) }

  let(:article) do
    build_stubbed(:article, with_tags: false, with_main_image: false,
                            user: build_stubbed(:user, :without_profile, profile_image: nil))
  end

  describe "#create?" do
    context "with a community leader" do
      let(:user) { base_user.tap { |u| u.add_role(:community_leader_level_1) } }

      it "permits" do
        expect(policy.create?).to be true
      end
    end

    context "with a regular user" do
      let(:user) { base_user }

      it "permits" do
        expect(policy.create?).to be true
      end
    end

    context "with no user" do
      let(:user) { nil }

      it "raises UserRequiredError" do
        expect { policy.create? }.to raise_error(ApplicationPolicy::UserRequiredError)
      end
    end

    context "with a suspended leader" do
      let(:user) do
        base_user.tap do |u|
          u.add_role(:community_leader_level_1)
          u.add_role(:suspended)
        end
      end

      it "raises UserSuspendedError" do
        expect { policy.create? }.to raise_error(ApplicationPolicy::UserSuspendedError)
      end
    end

    context "with a suspended user" do
      let(:user) do
        base_user.tap do |u|
          u.add_role(:suspended)
          u.update!(earned_favorites_count: 5)
        end
      end

      it "raises UserSuspendedError" do
        expect { policy.create? }.to raise_error(ApplicationPolicy::UserSuspendedError)
      end
    end
  end
end
