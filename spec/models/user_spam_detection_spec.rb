require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe User do
  describe "spam detection callback" do
    let_it_be(:user, refind: true) do
      RequestStore.clear!
      create(:user, :without_profile, profile_image: nil, email: "test@example.org")
    end

    context "when user gets spam role" do
      it "triggers spam detection" do
        expect { user.add_role(:spam) }.to change(Spam::DomainDetectorWorker.jobs, :size).by(1)
      end
    end

    context "when user gets suspended role" do
      it "triggers spam detection" do
        expect { user.add_role(:suspended) }.to change(Spam::DomainDetectorWorker.jobs, :size).by(1)
      end
    end

    context "when user gets other roles" do
      it "does not trigger spam detection" do
        expect { user.add_role(:trusted) }.not_to change(Spam::DomainDetectorWorker.jobs, :size)
      end
    end

    context "when domain should be skipped" do
      let(:user) do
        shared_domain = Spam::DomainDetector::POPULAR_SHARED_DOMAINS.first
        create(:user, :without_profile, profile_image: nil, email: "test@#{shared_domain}")
      end

      it "does not block popular domains" do
        expect { user.add_role(:spam) }.not_to change(BlockedEmailDomain, :count)
      end
    end
  end
end
